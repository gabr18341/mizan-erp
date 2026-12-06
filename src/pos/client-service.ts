// The selling logic of the device (TRD 04 §4, PRD 04 §5): the cart, discounts and their approvals, the checkout (the invoice
// and its number saved in one IndexedDB transaction, printed only after that), the offline credit check (Review Focus 3)
// and the drawer (TRD 04 §6). No network here: every document goes to the outbox and the sync worker uploads it.
import Decimal from "decimal.js";
import { roundMoney, roundToStep } from "@/lib/money";
import { DEFAULT_SCALE_CONFIG, parseScaleBarcode } from "@/lib/pos/scale-barcode";
import type { ScaleConfig } from "@/lib/pos/scale-barcode";
import { ArithmeticError, computeInvoice } from "./arithmetic";
import type { ArithResult } from "./arithmetic";
import { invoiceNumber, shareToken, uuidv7 } from "./ids";
import { addOutbox, commitNumbered, getMeta, unreflectedCredit } from "./local-repository";
import type { PosDb } from "./local-repository";
import type { Dec, LocalItem, LocalShift, PosCashMovementDoc, PosCommon, PosInvoice, PosPayment, PosShiftCloseDoc, PosShiftDoc, ServerPermission } from "./types";

export type PosErrorCode =
  | "EMPTY_CART"
  | "SUBSCRIPTION_ENDED"
  | "PAYMENT_SUM"
  | "PAYMENT_INVALID"
  | "RATE_MISSING"
  | "CREDIT_LIMIT"
  | "CREDIT_NOT_CACHED"
  | "CREDIT_CASH_CUSTOMER"
  | "DISCOUNT_EXCEEDS"
  | "SHIFT_OPEN"
  | "NO_SHIFT"
  | "INVALID_AMOUNT"
  | "NOT_FOUND";

export class PosError extends Error {
  constructor(readonly code: PosErrorCode) {
    super(code);
    this.name = "PosError";
  }
}

export type CartLine = {
  id: string;
  item_id: string;
  item_unit_id: string;
  name_ar: string;
  qty: Dec;
  unit_price: Dec;
  /** the line discount amount (from discount_pct, recomputed when the quantity changes) */
  discount: Dec;
  discount_pct: Dec | null;
  tax_id: string | null;
  tax_rate: Dec | null;
  tax_inclusive: boolean;
  weight_from_barcode: boolean;
  is_weighed: boolean;
  /** the device holds no price for this unit: the cashier must type one */
  needs_price: boolean;
};

type Cart = { lines: CartLine[]; customerId: string | null; headerPct: Dec | null; approverMemberId: string | null };
type Approval = { approverMemberId: string };
export type CreditCheck = { ok: true } | { ok: false; reason: "LIMIT" | "NOT_CACHED" | "CASH_CUSTOMER" };

const GRACE_MS = 3 * 86_400_000; // selling stops 3 days after the subscription ends (PRD 01 §6)
const DIGITS = /[٠-٩۰-۹]/g;
const AMOUNT = /^[0-9]{1,12}(\.[0-9]{1,2})?$/;
const QTY = /^[0-9]{1,14}(\.[0-9]{1,6})?$/;

/** Arabic-Indic and Persian digits as ASCII (a scanner sends ASCII; the search box may not). */
export function normalizeDigits(s: string): string {
  return s.replace(DIGITS, (d) => String((d.charCodeAt(0) & 0xf) % 10));
}

const emptyCart = (): Cart => ({ lines: [], customerId: null, headerPct: null, approverMemberId: null });
const fix2 = (d: Decimal) => d.toFixed(2);

export type PosClientDeps = {
  db: PosDb;
  cashierMemberId: string;
  now?: () => Date;
  /** prints the receipt; called only after the invoice is saved; a print failure never undoes the sale */
  print?: (invoice: PosInvoice) => void | Promise<void>;
};

export function createPosClient({ db, cashierMemberId, now = () => new Date(), print }: PosClientDeps) {
  let cart = emptyCart();

  async function setting<T>(key: string): Promise<T | undefined> {
    return (await db.settings.get(key))?.value as T | undefined;
  }

  async function hasPermission(memberId: string, perm: ServerPermission): Promise<boolean> {
    const u = await db.users.get(memberId);
    return !!u && u.permissions.includes(perm);
  }

  async function maxDiscountPct(): Promise<Decimal> {
    const b = await setting<Record<string, unknown>>("branch");
    const v = b?.max_discount_pct;
    return (typeof v === "number" || typeof v === "string") && /^[0-9]{1,3}(\.[0-9]{1,4})?$/.test(String(v)) && Number(v) <= 100
      ? new Decimal(v) : new Decimal(0);
  }

  async function usdRate(): Promise<Decimal | null> {
    const r = await db.rates.get("USD");
    return r?.rate ? new Decimal(r.rate) : null;
  }

  async function unitPrice(item: LocalItem, itemUnitId: string): Promise<Dec | null> {
    const lists = (await getMeta<PosCommon["price_lists"]>(db, "priceLists")) ?? [];
    const cust = cart.customerId ? await db.customers.get(cart.customerId) : undefined;
    const list = cust?.price_list_id ?? lists.find((l) => l.is_default)?.id;
    if (!list) return null;
    const p = await db.prices.get([itemUnitId, list]);
    if (!p) return null;
    if (item.price_currency === "SDG") return fix2(roundMoney(p.price));
    const rate = await usdRate();
    if (!rate) return null;
    const step = await setting<number | string>("price_rounding_step");
    return fix2(roundToStep(new Decimal(p.price).times(rate), typeof step === "number" || typeof step === "string" ? step : null));
  }

  async function newLine(item: LocalItem, itemUnitId: string, qty: Dec, fromScale: boolean): Promise<CartLine> {
    const tax = item.tax_id ? await db.taxes.get(item.tax_id) : undefined;
    const price = await unitPrice(item, itemUnitId);
    return {
      id: uuidv7(now().getTime()), item_id: item.id, item_unit_id: itemUnitId, name_ar: item.name_ar, qty,
      unit_price: price ?? "0.00", discount: "0.00", discount_pct: null, tax_id: item.tax_id,
      tax_rate: tax ? tax.rate : null, tax_inclusive: tax?.is_inclusive ?? false, weight_from_barcode: fromScale,
      is_weighed: item.is_weighed, needs_price: price === null,
    };
  }

  function lineDiscount(l: CartLine): Dec {
    if (!l.discount_pct) return "0.00";
    const gross = roundMoney(new Decimal(l.qty).times(l.unit_price));
    return fix2(roundMoney(gross.times(l.discount_pct).div(100)));
  }

  function headerAmount(): Dec {
    if (!cart.headerPct) return "0";
    const base = cart.lines.reduce((a, l) => a.plus(roundMoney(new Decimal(l.qty).times(l.unit_price))).minus(l.discount), new Decimal(0));
    return fix2(roundMoney(base.times(cart.headerPct).div(100)));
  }

  function refresh() {
    cart.lines = cart.lines.map((l) => ({ ...l, discount: lineDiscount(l) }));
  }

  function compute(): ArithResult {
    refresh();
    return computeInvoice(
      cart.lines.map((l) => ({ qty: l.qty, unitPrice: l.unit_price, discount: l.discount, taxRate: l.tax_rate, taxInclusive: l.tax_inclusive })),
      headerAmount(),
    );
  }

  async function scaleConfig(): Promise<ScaleConfig> {
    const c = await setting<Partial<ScaleConfig>>("scale_barcode");
    return c && typeof c === "object" ? { ...DEFAULT_SCALE_CONFIG, ...c } : DEFAULT_SCALE_CONFIG;
  }

  async function openShift(): Promise<LocalShift | undefined> {
    return db.shifts.where("status").equals("open").first();
  }

  async function canSellOnCredit(customerId: string, amount: Dec): Promise<CreditCheck> {
    const c = await db.customers.get(customerId);
    if (!c) return { ok: false, reason: "NOT_CACHED" };
    if (c.is_cash_customer) return { ok: false, reason: "CASH_CUSTOMER" };
    if (c.credit_limit === null) return { ok: true };
    const owed = new Decimal(c.balance).plus(await unreflectedCredit(db, customerId, c.snapshot_at)).plus(amount);
    return owed.gt(c.credit_limit) ? { ok: false, reason: "LIMIT" } : { ok: true };
  }

  return {
    lines: (): CartLine[] => {
      refresh();
      return cart.lines.map((l) => ({ ...l }));
    },
    customerId: () => cart.customerId,
    totals: (): ArithResult => compute(),

    /** A plain barcode first, then a scale label (weight or price). null = nothing sellable for this code. */
    async addByBarcode(raw: string): Promise<CartLine | null> {
      const code = normalizeDigits(raw.trim());
      if (!code) return null;
      const bc = await db.barcodes.get(code);
      if (bc) {
        const item = await db.items.get(bc.item_id);
        if (!item || !item.is_active) return null;
        const same = cart.lines.find((l) => l.item_unit_id === bc.item_unit_id && !l.weight_from_barcode && !l.discount_pct);
        if (same && !item.is_weighed) {
          same.qty = new Decimal(same.qty).plus(1).toString();
          return { ...same };
        }
        const line = await newLine(item, bc.item_unit_id, "1", false);
        cart.lines.push(line);
        return { ...line };
      }
      const scale = parseScaleBarcode(code, await scaleConfig());
      if (!scale) return null;
      const item = await db.items.where("scale_code").equals(scale.scaleCode).first();
      if (!item || !item.is_active || !item.is_weighed) return null;
      const unit = item.units.find((u) => u.unit_id === item.base_unit_id);
      if (!unit) return null;
      let qty = scale.value;
      const line = await newLine(item, unit.id, qty, true);
      if (scale.kind === "price") {
        if (line.needs_price || new Decimal(line.unit_price).isZero()) return null;
        qty = new Decimal(scale.value).div(line.unit_price).toDecimalPlaces(3, Decimal.ROUND_HALF_UP).toFixed(3);
        line.qty = qty;
      }
      cart.lines.push(line);
      return { ...line };
    },

    setQty(lineId: string, qty: Dec): void {
      const l = cart.lines.find((x) => x.id === lineId);
      if (!l) throw new PosError("NOT_FOUND");
      if (!QTY.test(qty) || new Decimal(qty).lte(0)) throw new PosError("INVALID_AMOUNT");
      l.qty = qty;
    },

    setPrice(lineId: string, price: Dec): void {
      const l = cart.lines.find((x) => x.id === lineId);
      if (!l) throw new PosError("NOT_FOUND");
      if (!AMOUNT.test(price)) throw new PosError("INVALID_AMOUNT");
      l.unit_price = fix2(new Decimal(price));
      l.needs_price = false;
    },

    removeLine(lineId: string): void {
      cart.lines = cart.lines.filter((l) => l.id !== lineId);
    },

    setCustomer(customerId: string | null): void {
      cart.customerId = customerId;
    },

    /**
     * A percentage off one line (lineId) or off the invoice (null). Above the branch's max_discount_pct it needs the cashier
     * to hold sales.discount.approve, or an approver who holds it (the caller has checked the approver's PIN with pin.verify).
     */
    async applyDiscount(lineId: string | null, pct: Dec, approval?: Approval): Promise<{ ok: true } | { ok: false; reason: "APPROVAL_REQUIRED" | "DISCOUNT_EXCEEDS" | "INVALID" }> {
      if (!/^[0-9]{1,3}(\.[0-9]{1,4})?$/.test(pct) || new Decimal(pct).gt(100)) return { ok: false, reason: "INVALID" };
      const p = new Decimal(pct);
      let approver: string | null = null;
      if (p.gt(await maxDiscountPct()) && !(await hasPermission(cashierMemberId, "sales.discount.approve"))) {
        if (!approval || !(await hasPermission(approval.approverMemberId, "sales.discount.approve"))) return { ok: false, reason: "APPROVAL_REQUIRED" };
        approver = approval.approverMemberId;
      }
      const before = structuredClone(cart);
      if (lineId === null) {
        cart.headerPct = p.isZero() ? null : p.toString();
      } else {
        const l = cart.lines.find((x) => x.id === lineId);
        if (!l) return { ok: false, reason: "INVALID" };
        l.discount_pct = p.isZero() ? null : p.toString();
      }
      try {
        compute();
      } catch (e) {
        cart = before;
        if (e instanceof ArithmeticError) return { ok: false, reason: "DISCOUNT_EXCEEDS" };
        throw e;
      }
      if (approver) cart.approverMemberId = approver;
      return { ok: true };
    },

    /** Parks the cart on the device (never uploaded) and starts an empty one. */
    async hold(): Promise<string> {
      const id = uuidv7(now().getTime());
      await db.held.put({ id, saved_at: now().toISOString(), cart: structuredClone(cart) });
      cart = emptyCart();
      return id;
    },

    async resume(id: string): Promise<void> {
      const h = await db.held.get(id);
      if (!h) throw new PosError("NOT_FOUND");
      cart = h.cart as Cart;
      await db.held.delete(id);
    },

    clear(): void {
      cart = emptyCart();
    },

    canSellOnCredit,

    /**
     * Saves the sale: the invoice and the next number in one transaction, then prints. payments: what the customer handed
     * over (SDG cash may exceed the total: the change is change_due; dollars cash: the change in SDG is
     * round_to_step(USD x rate - the rest), as the server computes it).
     */
    async checkout(payments: PosPayment[]): Promise<PosInvoice> {
      if (cart.lines.length === 0) throw new PosError("EMPTY_CART");
      const at = now();
      const ends = await getMeta<string | null>(db, "subscriptionEndsAt");
      if (ends && at.getTime() > new Date(ends).getTime() + GRACE_MS) throw new PosError("SUBSCRIPTION_ENDED");
      let t: ArithResult;
      try {
        t = compute();
      } catch (e) {
        if (e instanceof ArithmeticError) throw new PosError("DISCOUNT_EXCEEDS");
        throw e;
      }
      const total = new Decimal(t.total);

      // the payments
      if (payments.length === 0 || payments.length > 10) throw new PosError("PAYMENT_INVALID");
      for (const p of payments) {
        if (!AMOUNT.test(p.amount) || new Decimal(p.amount).lte(0)) throw new PosError("INVALID_AMOUNT");
        if ((p.method === "cash_usd") !== (p.currency === "USD")) throw new PosError("PAYMENT_INVALID");
      }
      const usd = payments.filter((p) => p.method === "cash_usd");
      if (usd.length > 1) throw new PosError("PAYMENT_INVALID");
      const credit = payments.filter((p) => p.method === "credit").reduce((a, p) => a.plus(p.amount), new Decimal(0));
      const others = payments.filter((p) => p.method !== "cash_usd").reduce((a, p) => a.plus(p.amount), new Decimal(0));
      let change = new Decimal(0);
      let rate: Decimal | null = null;
      if (usd.length === 1) {
        rate = await usdRate();
        if (!rate) throw new PosError("RATE_MISSING");
        const rest = total.minus(others);
        const value = roundMoney(new Decimal(usd[0].amount).times(rate));
        if (others.gt(total) || rest.lte(0) || value.lt(rest)) throw new PosError("PAYMENT_SUM");
        const step = await setting<number | string>("price_rounding_step");
        change = roundToStep(value.minus(rest), typeof step === "number" || typeof step === "string" ? step : null);
        if (change.gte(value) || (change.gt(0) && credit.gt(0))) throw new PosError("PAYMENT_SUM");
      } else {
        if (others.lt(total)) throw new PosError("PAYMENT_SUM");
        change = others.minus(total);
        if (change.gt(0) && (credit.gt(0) || !payments.some((p) => p.method === "cash" && new Decimal(p.amount).gt(change)))) {
          throw new PosError("PAYMENT_SUM");
        }
      }
      if (credit.gt(0)) {
        if (!cart.customerId) throw new PosError("CREDIT_CASH_CUSTOMER");
        const c = await canSellOnCredit(cart.customerId, credit.toString());
        if (!c.ok) throw new PosError(c.reason === "LIMIT" ? "CREDIT_LIMIT" : c.reason === "NOT_CACHED" ? "CREDIT_NOT_CACHED" : "CREDIT_CASH_CUSTOMER");
      }

      const terminal = await getMeta<PosCommon["terminal"]>(db, "terminal");
      if (!terminal) throw new PosError("NOT_FOUND");
      const shift = await openShift();
      const rateRow = rate ? await db.rates.get("USD") : undefined;
      const key = uuidv7(at.getTime());
      const snapshot = structuredClone(cart);
      const invoice = await commitNumbered<PosInvoice>(db, (counter) => ({
        key,
        doc: {
          client_uuid: key,
          number: invoiceNumber(terminal.code, counter),
          ...(shift ? { shift_client_uuid: shift.client_uuid } : {}),
          cashier_member_id: cashierMemberId,
          ...(snapshot.approverMemberId ? { approver_member_id: snapshot.approverMemberId } : {}),
          client_created_at: at.toISOString(),
          customer_id: snapshot.customerId,
          currency: "SDG",
          ...(rate && rateRow ? { rate_used: { USD: rate.toString(), effective_at: rateRow.effective_at } } : {}),
          lines: snapshot.lines.map((l, i) => ({
            item_id: l.item_id, item_unit_id: l.item_unit_id, qty: l.qty, unit_price: l.unit_price, discount: t.rows[i].discount,
            tax_id: l.tax_id, tax_amount: t.rows[i].tax, line_total: t.rows[i].lineTotal, weight_from_barcode: l.weight_from_barcode,
          })),
          discount: headerAmount(),
          totals: { subtotal: t.subtotal, discount_total: t.discountTotal, tax_total: t.taxTotal, total: t.total },
          payments: payments.map((p) => ({ method: p.method, amount: p.amount, currency: p.currency, ...(p.reference ? { reference: p.reference } : {}) })),
          change_due: fix2(change),
          type: "invoice",
          share_token: shareToken(),
        },
        extra: { customerId: snapshot.customerId, ...(credit.gt(0) ? { credit: fix2(credit) } : {}) },
      }));
      cart = emptyCart();
      if (print) {
        try {
          await print(invoice);
        } catch {
          // the sale is saved; the cashier can print it again from the list
        }
      }
      return invoice;
    },

    // ---------------------------------------------------------------- the drawer (TRD 04 §6)
    currentShift: openShift,

    async openShift(openingCash: Dec): Promise<PosShiftDoc> {
      if (!AMOUNT.test(openingCash)) throw new PosError("INVALID_AMOUNT");
      return db.transaction("rw", [db.shifts, db.outbox, db.meta], async () => {
        if (await openShift()) throw new PosError("SHIFT_OPEN");
        const at = now();
        const doc: PosShiftDoc = { client_uuid: uuidv7(at.getTime()), cashier_member_id: cashierMemberId, opened_at: at.toISOString(), opening_cash: fix2(new Decimal(openingCash)) };
        await db.shifts.put({ ...doc, status: "open" });
        await addOutbox(db, "shift", doc.client_uuid, doc);
        return doc;
      });
    },

    async cashMovement(kind: "in" | "out", amount: Dec, reason?: string): Promise<PosCashMovementDoc> {
      if (!AMOUNT.test(amount) || new Decimal(amount).lte(0)) throw new PosError("INVALID_AMOUNT");
      return db.transaction("rw", [db.shifts, db.outbox, db.meta], async () => {
        const shift = await openShift();
        if (!shift) throw new PosError("NO_SHIFT");
        const at = now();
        const doc: PosCashMovementDoc = { client_uuid: uuidv7(at.getTime()), shift_client_uuid: shift.client_uuid, kind, amount: fix2(new Decimal(amount)),
                                          ...(reason ? { reason } : {}), created_at: at.toISOString() };
        await addOutbox(db, "cash_movement", doc.client_uuid, doc);
        return doc;
      });
    },

    /** The expected cash from the device's own documents (the server computes it again, TRD 04 §6), and the close. */
    async closeShift(counted: Dec): Promise<PosShiftCloseDoc & { difference: Dec }> {
      if (!AMOUNT.test(counted)) throw new PosError("INVALID_AMOUNT");
      return db.transaction("rw", [db.shifts, db.outbox, db.meta], async () => {
        const shift = await openShift();
        if (!shift) throw new PosError("NO_SHIFT");
        let expected = new Decimal(shift.opening_cash);
        const rows = await db.outbox.toArray();
        for (const r of rows) {
          if (r.status === "discarded") continue;
          if (r.kind === "invoice") {
            const inv = r.doc as PosInvoice;
            if (inv.shift_client_uuid !== shift.client_uuid) continue;
            const cash = inv.payments.filter((p) => p.method === "cash").reduce((a, p) => a.plus(p.amount), new Decimal(0));
            expected = expected.plus(cash).minus(inv.change_due);
          } else if (r.kind === "cash_movement") {
            const m = r.doc as PosCashMovementDoc;
            if (m.shift_client_uuid !== shift.client_uuid) continue;
            expected = m.kind === "in" ? expected.plus(m.amount) : expected.minus(m.amount);
          }
        }
        const at = now();
        const doc: PosShiftCloseDoc = { shift_client_uuid: shift.client_uuid, closed_at: at.toISOString(), counted_cash: fix2(new Decimal(counted)), expected_cash: fix2(expected) };
        await db.shifts.update(shift.client_uuid, { status: "closed", closed_at: doc.closed_at });
        await addOutbox(db, "shift_close", `close:${shift.client_uuid}`, doc);
        return { ...doc, difference: fix2(new Decimal(counted).minus(expected)) };
      });
    },
  };
}

export type PosClient = ReturnType<typeof createPosClient>;
