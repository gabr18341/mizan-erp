// The selling logic of the device (TRD 04 §4, PRD 04 §5): the cart, discounts and their approvals, the checkout (the invoice
// and its number saved in one IndexedDB transaction, printed only after that), the offline credit check (Review Focus 3)
// and the drawer (TRD 04 §6). No network here: every document goes to the outbox and the sync worker uploads it.
//
// Who sells, and with whose rights (owner decision O41, nav N6 / N4b): the till sells only as the account signed in on the device (bootstrap
// / delta `me`); every document carries that member as its cashier, and the server refuses a document whose cashier is not the member who
// uploads it (CASHIER_NOT_UPLOADER). So the rights are that member's own: holds the right = clean; else a supervisor's POS PIN (a member
// who holds the right and has a POS PIN), always reviewed ("will be reviewed by the manager", reviewFlags). Nothing is written while the
// device still holds another member's unsent documents, or in another member's open shift.
import Decimal from "decimal.js";
import { roundMoney, roundToStep } from "@/lib/money";
import { parseScaleBarcode, scaleConfigFromSettings } from "@/lib/pos/scale-barcode";
import { ArithmeticError, computeInvoice, computeTax } from "./arithmetic";
import type { ArithResult } from "./arithmetic";
import { invoiceNumber, shareToken, uuidv7 } from "./ids";
import { settlePayments, previewPayment } from "./payment";
import type { PayContext, PayForm, PaymentPreview } from "./payment";
import { addOutbox, commitNumbered, customerLegal, foreignQueue, getBlocked, getMeta, signedInMember, unreflectedCredit } from "./local-repository";
import type { PosDb } from "./local-repository";
import { saleUnitId } from "./catalog";
import type {
  CashCounter,
  Dec,
  LocalItem,
  LocalShift,
  PosCashMovementDoc,
  PosCommon,
  PosInvoice,
  PosPayment,
  PosShiftCloseDoc,
  PosShiftDoc,
  PrintedCustomer,
  PrintedSeller,
  ServerPermission,
  ServerUnit,
} from "./types";

export type PosErrorCode =
  | "EMPTY_CART"
  | "SUBSCRIPTION_ENDED"
  /** the device clock is earlier than a server time the device already heard (by more than CLOCK_TOLERANCE_MS): set the date and time */
  | "CLOCK_BEHIND"
  | "BLOCKED"
  | "BUSY"
  | "PAYMENT_SUM"
  | "PAYMENT_INVALID"
  | "RATE_MISSING"
  | "CREDIT_LIMIT"
  | "CREDIT_NOT_CACHED"
  | "CREDIT_CASH_CUSTOMER"
  | "CREDIT_APPROVAL_REQUIRED"
  | "APPROVAL_REQUIRED"
  /** T009: a line sells for less than its item's lowest price: a supervisor's POS PIN (approveMinPrice) */
  | "MIN_PRICE_APPROVAL_REQUIRED"
  | "DISCOUNT_EXCEEDS"
  | "PRICE_NOT_ALLOWED"
  | "FRACTION_NOT_ALLOWED"
  | "COUNTER_REQUIRED"
  | "SHIFT_OPEN"
  | "NO_SHIFT"
  | "INVALID_AMOUNT"
  /** a quantity of more than 6 whole digits (a barcode scanned into the quantity field; review M8; the till's own check) */
  | "QTY_TOO_LARGE"
  /** a weighed line added from a card or a quick button whose weight was not typed yet (review M2; the till's own check, no server code) */
  | "WEIGHT_REQUIRED"
  /** a line the device has no price for, still waiting for its typed price (H2; the till's own check, no server code) */
  | "PRICE_REQUIRED"
  /**
   * an item the device has no price for, added by a cashier who may not type a price (pos.price.override): refused, never put in the cart
   * (owner decision 2026-12-17; the till's own check). `detail` = the item's Arabic name.
   */
  | "NO_PRICE"
  /** T009: the item is marked «not for sale» (is_sellable = false); `detail` = its Arabic name */
  | "NOT_FOR_SALE"
  /** a Bankak payment without its operation number (owner decision 2026-12-17; the till's own check) */
  | "BANK_REF_REQUIRED"
  | "NOT_FOUND"
  /** the till's cashier is not the account signed in on the device (O41) */
  | "NOT_SIGNED_IN"
  /** the device still holds another member's unsent documents: only that member's session may upload them (O41) */
  | "FOREIGN_QUEUE"
  /** the shift open on the device is another member's (O41) */
  | "SHIFT_FOREIGN";

export class PosError extends Error {
  /** detail: what the refusal is about, for the message (NO_PRICE, NOT_FOR_SALE: the item's Arabic name); itemId: the item (its name in the screen's language) */
  constructor(readonly code: PosErrorCode, readonly detail?: string, readonly itemId?: string) {
    super(code);
    this.name = "PosError";
  }
}

/** What R54 needs of a line's unit (the server's private.qty_fraction_check); undefined = the server did not say. */
type FractionRule = { weighedBase: boolean; isBase: boolean; factor: Dec; unitAllows?: boolean; baseAllows?: boolean; isWeighed: boolean };

export type CartLine = {
  id: string;
  item_id: string;
  item_unit_id: string;
  name_ar: string;
  qty: Dec;
  unit_price: Dec;
  /** the price list's price when the line was priced (the server's list_price); null = none (the cashier typed the price) */
  list_price: Dec | null;
  /** the line discount amount (from discount_pct, recomputed when the quantity changes) */
  discount: Dec;
  discount_pct: Dec | null;
  tax_id: string | null;
  tax_rate: Dec | null;
  tax_inclusive: boolean;
  weight_from_barcode: boolean;
  is_weighed: boolean;
  /** a USD-priced item converted at the cart's rate */
  usd_priced: boolean;
  /** the amount printed on a price-embedded scale label (the line is never re-priced) */
  scale_price: Dec | null;
  /** the device holds no price for this unit: the cashier must type one */
  needs_price: boolean;
  /**
   * a weighed item added from a card or a quick button (no scale label): its weight must be typed before the sale (review M2). Absent in
   * the held carts of an older build (= false). Never set by a scale-label scan, which carries the weight.
   */
  needs_weight?: boolean;
  /** a typed price the server will review (kept for held carts of an older build; O41: the cashier holds the right or may not type) */
  price_review: boolean;
  fraction: FractionRule;
};

type DiscountApproval = { by: string; pct: Dec; review: boolean };
/** T009: per line, what a supervisor agreed to sell one unit of it for (below its item's lowest price) */
type MinApproval = { by: string; nets: Record<string, Dec> };
/** T009: a line sold for less than its item's lowest price: both per unit of the line, in SDG */
export type BelowMin = { lineId: string; name_ar: string; item_id: string; item_unit_id: string; min: Dec; net: Dec };
type CreditApproval = { by: string; customerId: string; amount: Dec; review: boolean };
type Cart = {
  lines: CartLine[];
  customerId: string | null;
  headerPct: Dec | null;
  /** the USD rate the cart's prices were shown at (sent as rate_used) */
  rate: Dec | null;
  approvals: { discount?: DiscountApproval; credit?: CreditApproval; min?: MinApproval };
  /**
   * T7-A5: the customer as the till showed him when he was chosen (setCustomer, from the cache then; null = the cash customer, none, or
   * not cached). The sale keeps the cache row as of the sale when there is one, else this, so a customer a delta took out of the cache
   * while the cart was open (or held) is still named on the paper. Absent from a held cart of an older build (normalize: null).
   */
  customerShown: PrintedCustomer | null;
};
type Approval = { approverMemberId: string };
export type CreditCheck = { ok: true } | { ok: false; reason: "LIMIT" | "NOT_CACHED" | "CASH_CUSTOMER" };
export type DiscountResult =
  | { ok: true; review: boolean }
  /** below: the lines that this discount would sell below their lowest price (the approval covers them too) */
  | { ok: false; reason: "APPROVAL_REQUIRED" | "DISCOUNT_EXCEEDS" | "INVALID" | "APPROVER_BOTH"; below?: BelowMin[] };
export type ReviewFlag = "discount" | "minPrice" | "credit" | "price";
/** A line taken out of the cart, with its place and the cart's dollar rate then (restoreLine puts it back). */
export type RemovedLine = { line: CartLine; index: number; rate: Dec | null };

/**
 * What restoreLine did: put the line back (merged = it went into an identical line added since, as addUnit would merge it), or why not:
 * "present" = it is in the cart already; "rate" = a dollar line with a typed price and the cart now uses another dollar rate.
 */
export type RestoreResult = { ok: true; line: CartLine; merged: boolean } | { ok: false; reason: "present" | "rate" };

const GRACE_MS = 3 * 86_400_000; // selling stops 3 days after the subscription ends (PRD 01 §6)
/**
 * fix round 1 (I2): the device clock may run this far behind the latest server time the device holds (bootstrap / delta server_time,
 * which lags the server clock by one minute, and the server_time of every upload answer) before the till refuses to sell (CLOCK_BEHIND).
 * 30 minutes: an ordinary drift or a slow phone clock passes, a clock set back by hours or days (to date sales inside an ended
 * subscription) does not.
 */
export const CLOCK_TOLERANCE_MS = 30 * 60_000;
const DIGITS = /[٠-٩۰-۹]/g;
const AMOUNT = /^[0-9]{1,12}(\.[0-9]{1,2})?$/;
/**
 * A quantity: at most 6 whole digits (999,999), so a barcode scanned into a quantity field (13 digits) is refused, never sold as a
 * quantity; up to 6 decimals.
 */
const QTY = /^[0-9]{1,6}(\.[0-9]{1,6})?$/;

/** Arabic-Indic and Persian digits as ASCII (a scanner sends ASCII; the search box may not). */
export function normalizeDigits(s: string): string {
  return s.replace(DIGITS, (d) => String((d.charCodeAt(0) & 0xf) % 10));
}

/**
 * R54 / O22 exactly as private.qty_fraction_check: a weighed item in its base unit takes 3 decimals; any other fraction needs a unit
 * that allows fractions; a quantity in another unit must also be whole in a base unit that does not (a weighed item: 3 decimals).
 * A flag the server did not send (undefined) is not judged here: the server still checks it.
 */
export function fractionError(rule: FractionRule, qty: Dec): "fraction_not_allowed" | "fraction_base_qty" | null {
  const q = new Decimal(qty);
  if (rule.weighedBase) return q.eq(q.toDecimalPlaces(3)) ? null : "fraction_not_allowed";
  if (!q.isInteger() && rule.unitAllows === false) return "fraction_not_allowed";
  if (!rule.isBase) {
    const b = q.times(rule.factor);
    if (!b.isInteger() && !(rule.isWeighed && b.eq(b.toDecimalPlaces(3))) && rule.baseAllows === false) return "fraction_base_qty";
  }
  return null;
}

const emptyCart = (): Cart => ({ lines: [], customerId: null, headerPct: null, rate: null, approvals: {}, customerShown: null });

/** M7 / T7-A5: what an invoice keeps of a cached customer (null for the cash customer or none). */
function shownCustomer(c: (Parameters<typeof customerLegal>[0] & { name: string; is_cash_customer: boolean }) | null | undefined): PrintedCustomer | null {
  if (!c || c.is_cash_customer) return null;
  const legal = customerLegal(c);
  return { name: c.name, taxNumber: legal.taxNumber, commercialRegistration: legal.commercialRegistration };
}

/** T7-A1: what an invoice keeps of the cached company (its name and its legal identity at the sale; never the email). */
function sellerOf(c: Partial<PosCommon["company"]> | null | undefined): PrintedSeller | undefined {
  // fix round 1: only a missing company leaves the seller out; a blank or missing name is kept as "" with the identity, and the print
  // then shows the cached name of the day (receiptSeller), never nothing
  if (!c || typeof c !== "object") return undefined;
  const text = (v: unknown) => (typeof v === "string" && v.trim() !== "" ? v : null);
  return {
    name: typeof c.name === "string" && c.name.trim() !== "" ? c.name : "", legal_name: text(c.legal_name), name_en: text(c.name_en), tax_number: text(c.tax_number),
    commercial_registration: text(c.commercial_registration), address: text(c.address), city: text(c.city), country: text(c.country),
    phone: text(c.phone),
  };
}
const fix2 = (d: Decimal) => d.toFixed(2);

/** a line's discount amount from its percentage (recomputed whenever the quantity changes) */
function lineDiscountOf(l: CartLine): Dec {
  if (!l.discount_pct) return "0.00";
  const gross = roundMoney(new Decimal(l.qty).times(l.unit_price));
  return fix2(roundMoney(gross.times(l.discount_pct).div(100)));
}

/** the invoice discount amount from its percentage, on the lines after their own discounts */
function headerAmountOf(lines: CartLine[], headerPct: Dec | null): Dec {
  if (!headerPct) return "0";
  const base = lines.reduce((a, l) => a.plus(roundMoney(new Decimal(l.qty).times(l.unit_price))).minus(l.discount), new Decimal(0));
  return fix2(roundMoney(base.times(headerPct).div(100)));
}

/**
 * What a held cart's row says (M3): how many lines, its total as the till would charge it now (null = it cannot be totalled) and its
 * customer. Reads the stored cart only.
 */
export function heldSummary(raw: unknown): { lines: number; total: Dec | null; customerId: string | null; unpriced: number } {
  const c = (raw ?? {}) as Partial<Cart>;
  const lines = (c.lines ?? []).map((l) => ({ ...l, discount: lineDiscountOf(l) }));
  let total: Dec | null = null;
  try {
    total = computeInvoice(
      lines.map((l) => ({ qty: l.qty, unitPrice: l.unit_price, discount: l.discount, taxRate: l.tax_rate, taxInclusive: l.tax_inclusive })),
      headerAmountOf(lines, c.headerPct ?? null),
    ).total;
  } catch {
    total = null;
  }
  return { lines: lines.length, total, customerId: c.customerId ?? null, unpriced: lines.filter((l) => l.needs_price).length };
}

export type PosClientDeps = {
  db: PosDb;
  cashierMemberId: string;
  now?: () => Date;
  /** prints the receipt; called only after the invoice is saved; a print failure never undoes the sale */
  print?: (invoice: PosInvoice) => void | Promise<void>;
};

export function createPosClient({ db, cashierMemberId, now = () => new Date(), print }: PosClientDeps) {
  let cart = emptyCart();
  let inFlight = false;
  /** the credit of the last checkout that asked for a supervisor (approveCredit approves that amount) */
  let pendingCredit: Dec | null = null;
  /** what the server will review in the last sale saved */
  let lastFlags: ReviewFlag[] = [];
  /**
   * The cart's changes that read IndexedDB run one after another (adds, restore, hold, resume, clear, checkout): two quick taps on a card
   * (or two scans in a burst) run side by side would both miss the line the other is adding and open two lines of one; a tap still being
   * looked up when the cashier holds, clears or pays lands in the cart it was made for, never in the next one or between checkout's
   * totals and its snapshot.
   */
  let adding: Promise<unknown> = Promise.resolve();
  function serial<T>(fn: () => Promise<T>): Promise<T> {
    const run = adding.then(fn, fn);
    adding = run.catch(() => {});
    return run;
  }

  async function setting<T>(key: string): Promise<T | undefined> {
    return (await db.settings.get(key))?.value as T | undefined;
  }

  /** price_rounding_step only as a JSON number, as the server reads it (E3-M3) */
  async function roundingStep(): Promise<number | null> {
    const step = await setting<unknown>("price_rounding_step");
    return typeof step === "number" && Number.isFinite(step) ? step : null;
  }

  /** the cashier's own rights (O41: the cashier is the uploader, so there is no minimum of two members any more); clean = holds it */
  async function rights(perm: ServerPermission): Promise<{ cashier: boolean; clean: boolean }> {
    const c = await db.users.get(cashierMemberId);
    const cashier = !!c && c.permissions.includes(perm);
    return { cashier, clean: cashier };
  }
  // (clean === cashier: the branches that once reviewed "only the cashier holds it" were removed in N4b round 1)

  /**
   * O41: a document is written only as the member signed in on the device, and never behind another member's unsent documents (the
   * upload of this session stops at them, so this member's documents would wait behind them for good).
   */
  async function assertSeller(): Promise<void> {
    const me = await signedInMember(db);
    if (me === null || me !== cashierMemberId) throw new PosError("NOT_SIGNED_IN");
    if (await foreignQueue(db, me)) throw new PosError("FOREIGN_QUEUE");
  }

  /** a member who may approve on this device: not the cashier, holds the right and pos.use, and has an offline POS PIN */
  async function canApprove(memberId: string, perm: ServerPermission): Promise<boolean> {
    if (memberId === cashierMemberId) return false;
    const u = await db.users.get(memberId);
    return !!u && !!u.pos_pin_hash && u.permissions.includes("pos.use") && u.permissions.includes(perm);
  }

  async function holds(memberId: string, perm: ServerPermission): Promise<boolean> {
    return !!(await db.users.get(memberId))?.permissions.includes(perm);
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

  /** the cart's price list: its customer's, else the cash customer's (the server prices a sale without a customer so, E3-M7), else the default */
  async function priceListId(): Promise<string | undefined> {
    const lists = (await getMeta<PosCommon["price_lists"]>(db, "priceLists")) ?? [];
    const cust = cart.customerId
      ? await db.customers.get(cart.customerId)
      : await db.customers.filter((c) => c.is_cash_customer && c.is_active).first();
    return cust?.price_list_id ?? lists.find((l) => l.is_default)?.id;
  }

  /** A price-list price as the till sells it: SDG rounded to the piastre; USD converted at `rate` and rounded to the step. */
  function shownPrice(currency: LocalItem["price_currency"], price: Dec, rate: Decimal | null, step: number | null): Dec | null {
    if (currency === "SDG") return fix2(roundMoney(price));
    if (!rate) return null;
    return fix2(roundToStep(new Decimal(price).times(rate), step));
  }

  async function unitPrice(item: LocalItem, itemUnitId: string): Promise<Dec | null> {
    const list = await priceListId();
    if (!list) return null;
    const p = await db.prices.get([itemUnitId, list]);
    if (!p) return null;
    if (item.price_currency === "SDG") return shownPrice("SDG", p.price, null, null);
    const rate = cart.rate ? new Decimal(cart.rate) : await usdRate();
    if (!rate) return null;
    cart.rate = rate.toString();
    return shownPrice("USD", p.price, rate, await roundingStep());
  }

  async function fractionRule(item: LocalItem, itemUnitId: string): Promise<FractionRule> {
    const units = (await getMeta<ServerUnit[]>(db, "units")) ?? [];
    const iu = item.units.find((u) => u.id === itemUnitId);
    const flag = (unitId: string | undefined) => {
      const v = units.find((u) => u.id === unitId)?.allows_fractions;
      return typeof v === "boolean" ? v : undefined;
    };
    const isBase = iu?.unit_id === item.base_unit_id;
    return {
      weighedBase: item.is_weighed && isBase, isBase, factor: iu?.factor ?? "1", isWeighed: item.is_weighed,
      unitAllows: flag(iu?.unit_id), baseAllows: flag(item.base_unit_id),
    };
  }

  async function newLine(item: LocalItem, itemUnitId: string, qty: Dec, fromScale: boolean): Promise<CartLine> {
    const tax = item.tax_id ? await db.taxes.get(item.tax_id) : undefined;
    const price = await unitPrice(item, itemUnitId);
    // no price on the device: only a cashier who may type one gets the line (it asks for the price); anyone else is refused before the
    // line exists, with where the price is set (owner decision 2026-12-17)
    if (price === null && !(await rights("pos.price.override")).cashier) throw new PosError("NO_PRICE", item.name_ar, item.id);
    return {
      id: uuidv7(now().getTime()), item_id: item.id, item_unit_id: itemUnitId, name_ar: item.name_ar, qty,
      unit_price: price ?? "0.00", list_price: price, discount: "0.00", discount_pct: null, tax_id: item.tax_id,
      tax_rate: tax ? tax.rate : null, tax_inclusive: tax?.is_inclusive ?? false, weight_from_barcode: fromScale,
      is_weighed: item.is_weighed, usd_priced: item.price_currency === "USD", scale_price: null, needs_price: price === null,
      price_review: false, fraction: await fractionRule(item, itemUnitId),
    };
  }

  /**
   * One more of an item's unit, by a plain barcode, a product card or a quick button (one rule for all of them): the line of that unit
   * that came from no scale label and has no discount takes one more, unless the item is weighed (each weighing is its own line); else a
   * new line of one, priced from the cart's price list.
   */
  /** the line of this unit that one more would go into (never for a weighed item, a scale label or a discounted line) */
  function mergeTarget(itemUnitId: string, isWeighed: boolean, except?: string): CartLine | undefined {
    if (isWeighed) return undefined;
    return cart.lines.find((l) => l.id !== except && l.item_unit_id === itemUnitId && !l.weight_from_barcode && !l.discount_pct);
  }

  async function addUnit(item: LocalItem, itemUnitId: string): Promise<CartLine> {
    const same = mergeTarget(itemUnitId, item.is_weighed);
    // a line still waiting for its price (a cart held by a member who may type one): one more of it is refused too, for a cashier who may
    // not type the price (owner decision 1, review M-e)
    if (same?.needs_price && !(await rights("pos.price.override")).cashier) throw new PosError("NO_PRICE", item.name_ar, item.id);
    if (same) {
      same.qty = new Decimal(same.qty).plus(1).toString();
      return { ...same };
    }
    const line = await newLine(item, itemUnitId, "1", false);
    cart.lines.push(line);
    return { ...line };
  }

  /** T009: an item marked «not for sale» is refused with its name, whatever way it was asked for */
  function forSale(item: LocalItem): void {
    if (item.is_sellable === false) throw new PosError("NOT_FOR_SALE", item.name_ar, item.id);
  }

  /** A plain barcode first, then a scale label (weight or price). null = nothing sellable for this code. */
  async function addByBarcodeNow(raw: string): Promise<CartLine | null> {
    const code = normalizeDigits(raw.trim());
    if (!code) return null;
    const bc = await db.barcodes.get(code);
    if (bc) {
      const item = await db.items.get(bc.item_id);
      if (!item || !item.is_active) return null;
      forSale(item);
      return addUnit(item, bc.item_unit_id);
    }
    // the company's label layout, read as the server reads it (snake_case keys; a malformed setting reads no label: E3-I3)
    const cfg = scaleConfigFromSettings(await setting<unknown>("scale_barcode"));
    const scale = cfg ? parseScaleBarcode(code, cfg) : null;
    if (!scale) return null;
    const item = await db.items.where("scale_code").equals(scale.scaleCode).first();
    if (!item || !item.is_active || !item.is_weighed) return null;
    forSale(item);
    const unit = item.units.find((u) => u.unit_id === item.base_unit_id);
    if (!unit) return null;
    const line = await newLine(item, unit.id, scale.value, true);
    if (scale.kind === "price") {
      if (line.needs_price || new Decimal(line.unit_price).isZero()) return null;
      line.qty = new Decimal(scale.value).div(line.unit_price).toDecimalPlaces(3, Decimal.ROUND_HALF_UP).toFixed(3);
      line.scale_price = scale.value;
    }
    if (fractionError(line.fraction, line.qty)) throw new PosError("FRACTION_NOT_ALLOWED");
    cart.lines.push(line);
    return { ...line };
  }

  /**
   * One more of an item without scanning (a shop with no scanner, an item with no barcode): the product card or a quick button. The
   * unit is one of the item's own (its default sale unit, else the base unit, when omitted); exactly the rules of a scanned plain barcode (addUnit, newLine). null =
   * no such active item or unit on the device.
   */
  async function addItemNow(itemId: string, itemUnitId?: string | null): Promise<CartLine | null> {
    const item = await db.items.get(itemId);
    if (!item || !item.is_active) return null;
    forSale(item);
    const unit = item.units.find((u) => u.id === (itemUnitId ? itemUnitId : saleUnitId(item)));
    if (!unit) return null;
    const added = await addUnit(item, unit.id);
    // a weighed item sold by weight (its base unit): a tap says which item, not how much; the weight is typed on the line (review M2)
    if (added.fraction.weighedBase) {
      const line = cart.lines.find((l) => l.id === added.id);
      if (line) line.needs_weight = true;
      return { ...added, needs_weight: true };
    }
    return added;
  }

  async function holdNow(): Promise<string> {
    const id = uuidv7(now().getTime());
    await db.held.put({ id, saved_at: now().toISOString(), cart: structuredClone(cart), member: cashierMemberId });
    cart = emptyCart();
    return id;
  }

  async function restoreNow(removed: RemovedLine): Promise<RestoreResult> {
    const line: CartLine = { ...removed.line };
    if (cart.lines.some((l) => l.id === line.id)) return { ok: false, reason: "present" };
    const listPriced = line.list_price !== null && line.unit_price === line.list_price && line.scale_price === null;
    const item = await db.items.get(line.item_id);
    if (listPriced && item) {
      // priced again as a new line would be now (the customer's list, the cart's dollar rate: unitPrice sets it when the cart has none)
      const price = await unitPrice(item, line.item_unit_id);
      if (price !== null) {
        line.unit_price = price;
        line.list_price = price;
      }
    } else if (line.usd_priced) {
      if (cart.rate !== null && removed.rate !== null && cart.rate !== removed.rate) return { ok: false, reason: "rate" };
      cart.rate = cart.rate ?? removed.rate;
    }
    const into = !line.weight_from_barcode && !line.discount_pct ? mergeTarget(line.item_unit_id, line.is_weighed) : undefined;
    // review I1: merge only into a line at the same price; a typed price (or a line still waiting for one) on either side would be
    // lost in the merge, so the line goes back on its own at its old place instead
    const samePrice = !!into && into.unit_price === line.unit_price && into.list_price === line.list_price
      && !into.needs_price && !line.needs_price;
    if (into && samePrice) {
      into.qty = new Decimal(into.qty).plus(line.qty).toString();
      return { ok: true, line: { ...into }, merged: true };
    }
    const at = Math.min(Math.max(removed.index, 0), cart.lines.length);
    cart.lines.splice(at, 0, line);
    return { ok: true, line: { ...line }, merged: false };
  }

  const lineDiscount = lineDiscountOf;
  const headerAmount = (): Dec => headerAmountOf(cart.lines, cart.headerPct);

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

  /**
   * The server's discount measure (sales_invoice_post_core, ruling S18): per line, its EFFECTIVE percentage against the list price,
   * net of tax on both sides, the line and the invoice discount together (10% + 10% is 19%); a line with no list price is measured
   * against its own gross; a price above the list is no discount. need = some line goes over the branch limit (E3-I8).
   */
  async function discountMeasure(t: ArithResult): Promise<{ need: boolean; pct: Decimal }> {
    const max = await maxDiscountPct();
    let need = false;
    let pct = new Decimal(0);
    cart.lines.forEach((l, i) => {
      const b0 = l.list_price === null ? new Decimal(t.rows[i].gross) : roundMoney(new Decimal(l.list_price).times(l.qty));
      const base = l.tax_rate === null ? b0 : computeTax(b0, new Decimal(l.tax_rate), l.tax_inclusive).net;
      const after = new Decimal(t.rows[i].net);
      if (base.gt(0) && after.lt(base)) {
        const p = base.minus(after).times(100).div(base);
        if (p.gt(pct)) pct = p;
        if (base.minus(after).times(100).gt(max.times(base))) need = true;
      }
    });
    return { need, pct: pct.toDecimalPlaces(4, Decimal.ROUND_HALF_UP) };
  }

  /**
   * T009: the lines sold for less than their item's lowest price, by the server's comparison (private.min_price_lines): what the line is sold for after its
   * discount and its share of the invoice's, against round(quantity x the lowest price of its unit); a dollar item's is converted at the cart's rate and
   * rounded as its list price is. An item without one, or no longer on the device, or a dollar item with no rate, is not asked about.
   */
  async function belowMin(t: ArithResult): Promise<BelowMin[]> {
    const items = await db.items.bulkGet(cart.lines.map((l) => l.item_id));
    if (!items.some((i) => i?.min_sale_price)) return [];
    const [rate, step] = [cart.rate ? new Decimal(cart.rate) : await usdRate(), await roundingStep()];
    return cart.lines.flatMap((l, i): BelowMin[] => {
      const item = items[i];
      const unit = item?.units.find((u) => u.id === l.item_unit_id);
      if (!item?.min_sale_price || !unit) return [];
      const min = shownPrice(item.price_currency, new Decimal(item.min_sale_price).times(unit.factor).toString(), rate, step);
      if (min === null) return [];
      const after = new Decimal(t.rows[i].gross).minus(t.rows[i].discount).minus(t.rows[i].headerDiscount);
      if (after.gte(roundMoney(new Decimal(min).times(l.qty)))) return [];
      return [{ lineId: l.id, name_ar: l.name_ar, item_id: l.item_id, item_unit_id: l.item_unit_id, min, net: after.div(l.qty).toString() }];
    });
  }

  /** the approval holds while no line went lower than what was agreed for it (two piastres a line: the rounding of a changed quantity) */
  function minAgreed(below: BelowMin[]): boolean {
    const a = cart.approvals.min;
    return !!a && below.every((b) => {
      const qty = cart.lines.find((l) => l.id === b.lineId)?.qty ?? "1";
      return a.nets[b.lineId] !== undefined && new Decimal(b.net).times(qty).plus("0.02").gte(new Decimal(a.nets[b.lineId]).times(qty));
    });
  }
  const netsOf = (below: BelowMin[]): MinApproval["nets"] => Object.fromEntries(below.map((b) => [b.lineId, b.net]));

  /** one approver per invoice (approver_member_id): what another supervisor approved moves to this one, only if they may approve it too */
  async function takeOver(by: string): Promise<boolean> {
    const { discount, min, credit } = cart.approvals;
    const other = (a: { by: string } | undefined) => !!a && a.by !== cashierMemberId && a.by !== by;
    if ((other(discount) || other(min)) && !(await holds(by, "sales.discount.approve"))) return false;
    if (other(credit) && !(await holds(by, "sales.credit.override"))) return false;
    for (const a of [discount, min, credit]) if (a && other(a)) a.by = by;
    return true;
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

  async function assertCanSell(at: Date): Promise<void> {
    if (await getBlocked(db)) throw new PosError("BLOCKED");
    const ends = await getMeta<string | null>(db, "subscriptionEndsAt");
    if (ends && at.getTime() > new Date(ends).getTime() + GRACE_MS) throw new PosError("SUBSCRIPTION_ENDED");
    // fix round 1 (I2): a clock set back never dates a sale before what the server already told the device
    const [delta, upload] = await Promise.all([getMeta<string>(db, "lastDeltaAt"), getMeta<string>(db, "lastServerAt")]);
    const heard = Math.max(delta ? Date.parse(delta) + 60_000 : -Infinity, upload ? Date.parse(upload) : -Infinity);
    if (Number.isFinite(heard) && at.getTime() < heard - CLOCK_TOLERANCE_MS) throw new PosError("CLOCK_BEHIND");
  }

  function normalize(c: Partial<Cart>): Cart {
    return { ...emptyCart(), ...c, approvals: c.approvals ?? {} };
  }

  function reviewFlags(): ReviewFlag[] {
    const out: ReviewFlag[] = [];
    if (cart.approvals.discount?.review) out.push("discount");
    if (cart.approvals.min) out.push("minPrice");
    if (cart.approvals.credit?.review) out.push("credit");
    if (cart.lines.some((l) => l.price_review)) out.push("price");
    return out;
  }

  return {
    lines: (): CartLine[] => {
      refresh();
      return cart.lines.map((l) => ({ ...l }));
    },
    customerId: () => cart.customerId,
    /** the invoice discount's percentage (null = none) */
    headerPct: () => cart.headerPct,
    totals: (): ArithResult => compute(),
    /** what the server will review in this cart (the till says "will be reviewed by the manager") */
    reviewFlags,
    /** the review flags of the last sale saved (the "will be reviewed by the manager" note after the sale) */
    lastReviewFlags: (): ReviewFlag[] => [...lastFlags],

    /** A plain barcode first, then a scale label (weight or price). null = nothing sellable for this code. */
    addByBarcode(raw: string): Promise<CartLine | null> {
      return serial(() => addByBarcodeNow(raw));
    },

    /** One more of an item's unit without a barcode: see addItemNow. */
    addItem(itemId: string, itemUnitId?: string | null): Promise<CartLine | null> {
      return serial(() => addItemNow(itemId, itemUnitId));
    },

    /**
     * What a card shows for each unit of these items: the price a line would get now (the cart's price list; a USD price at the cart's
     * rate, else the cached one, and the rounding step), by item_unit_id; null = the device holds none (the line would ask for a price).
     * Reads only: the cart's rate is not fixed by looking.
     */
    /**
     * What catalogPrices depends on besides the items: the cart's price list, the dollar rate it would use and the rounding step. A few
     * small reads: the till compares it after a sync and prices the catalogue again only when it changed (review M1).
     */
    async pricingKey(): Promise<string> {
      const list = await priceListId();
      const rate = cart.rate ? new Decimal(cart.rate) : await usdRate();
      const step = await roundingStep();
      return `${list ?? ""}|${rate?.toString() ?? ""}|${step ?? ""}`;
    },

    async catalogPrices(items: LocalItem[]): Promise<Record<string, Dec | null>> {
      const out: Record<string, Dec | null> = {};
      const list = await priceListId();
      const rate = cart.rate ? new Decimal(cart.rate) : await usdRate();
      const step = await roundingStep();
      const byUnit = new Map<string, Dec>();
      if (list) for (const p of await db.prices.filter((x) => x.price_list_id === list).toArray()) byUnit.set(p.item_unit_id, p.price);
      for (const it of items) {
        for (const u of it.units) {
          const p = byUnit.get(u.id);
          out[u.id] = p === undefined ? null : shownPrice(it.price_currency, p, rate, step);
        }
      }
      return out;
    },

    setQty(lineId: string, qty: Dec): void {
      const l = cart.lines.find((x) => x.id === lineId);
      if (!l) throw new PosError("NOT_FOUND");
      // more than 6 whole digits: most likely a barcode scanned into the field; said as such (review M8), still nothing sold
      if (/^[0-9]{7,}(\.[0-9]*)?$/.test(qty)) throw new PosError("QTY_TOO_LARGE");
      if (!QTY.test(qty) || new Decimal(qty).lte(0)) throw new PosError("INVALID_AMOUNT");
      // the server refuses the sale otherwise (fraction_not_allowed / fraction_base_qty), after the customer has paid (E3-I4)
      if (fractionError(l.fraction, qty)) throw new PosError("FRACTION_NOT_ALLOWED");
      l.qty = qty;
      l.needs_weight = false;
    },

    /**
     * The price of a line the device has no price for. It needs pos.price.override (S18, E3-M6): the cashier (O41: the uploader too)
     * must hold it.
     */
    async setPrice(lineId: string, price: Dec): Promise<void> {
      const l = cart.lines.find((x) => x.id === lineId);
      if (!l) throw new PosError("NOT_FOUND");
      if (!AMOUNT.test(price)) throw new PosError("INVALID_AMOUNT");
      const r = await rights("pos.price.override");
      if (!r.cashier) throw new PosError("PRICE_NOT_ALLOWED");
      l.unit_price = fix2(new Decimal(price));
      l.needs_price = false;
      l.price_review = false; // O41: the cashier who may type a price is the uploader (round 1, minor 3)
    },

    /** Takes a line out of the cart; the answer lets restoreLine put it back exactly (the undo after a removal). null = no such line. */
    removeLine(lineId: string): RemovedLine | null {
      const index = cart.lines.findIndex((l) => l.id === lineId);
      if (index < 0) return null;
      const removed: RemovedLine = { line: { ...cart.lines[index] }, index, rate: cart.rate };
      cart.lines = cart.lines.filter((l) => l.id !== lineId);
      if (!cart.lines.some((l) => l.usd_priced)) cart.rate = null;
      return removed;
    },

    /**
     * Undo of a removal: the line back where it was, as it was (quantity, discount, flags). Into an identical line added since when addUnit
     * would merge them (same unit, no scale label, no discount, not weighed). A line still at its list price is priced again from the
     * cart's list now (its customer may have changed, as setCustomer does); a dollar line with a typed price needs the cart's rate unchanged.
     */
    restoreLine(removed: RemovedLine): Promise<RestoreResult> {
      return serial(() => restoreNow(removed));
    },

    /** The sale's customer; the lines still at a list price are priced again from that customer's list (E3-M7). */
    setCustomer(customerId: string | null): Promise<void> {
      // T007 Task 3 fix round 1: one change of the cart at a time (serial), and the customer's id and how he was shown are set together,
      // after the cache read: two quick choices, or a checkout in between, never pair one customer's id with another's name
      return serial(async () => {
        const row = customerId ? await db.customers.get(customerId) : undefined;
        cart.customerId = customerId;
        // T7-A5: the customer as shown now, kept in the cart (held carts too) in case he leaves the cache before the sale
        cart.customerShown = customerId ? shownCustomer(row) : null;
        delete cart.approvals.credit;
        for (const l of cart.lines) {
          if (l.list_price === null || l.unit_price !== l.list_price || l.scale_price !== null) continue;
          const item = await db.items.get(l.item_id);
          const price = item ? await unitPrice(item, l.item_unit_id) : null;
          if (price !== null) {
            l.unit_price = price;
            l.list_price = price;
          }
        }
      });
    },

    /**
     * A percentage off one line (lineId) or off the invoice (null). Judged as the server judges it (discountMeasure); above the branch
     * limit it needs sales.discount.approve: clean when the cashier (O41: the uploader) holds it,
     * else an approver's POS PIN (the caller has checked it with pin.verify; reviewed).
     */
    async applyDiscount(lineId: string | null, pct: Dec, approval?: Approval): Promise<DiscountResult> {
      if (!/^[0-9]{1,3}(\.[0-9]{1,4})?$/.test(pct) || new Decimal(pct).gt(100)) return { ok: false, reason: "INVALID" };
      const p = new Decimal(pct);
      const before = structuredClone(cart);
      const revert = <T,>(r: T): T => {
        cart = before;
        return r;
      };
      if (lineId === null) {
        cart.headerPct = p.isZero() ? null : p.toString();
      } else {
        const l = cart.lines.find((x) => x.id === lineId);
        if (!l) return { ok: false, reason: "INVALID" };
        l.discount_pct = p.isZero() ? null : p.toString();
      }
      let t: ArithResult;
      try {
        t = compute();
      } catch (e) {
        if (e instanceof ArithmeticError) return revert({ ok: false, reason: "DISCOUNT_EXCEEDS" });
        throw e;
      }
      const m = await discountMeasure(t);
      const below = await belowMin(t);
      if (!m.need) {
        delete cart.approvals.discount;
        return { ok: true, review: false };
      }
      const r = await rights("sales.discount.approve");
      if (r.clean) {
        delete cart.approvals.discount;
        return { ok: true, review: false };
      }
      // O41 (round 1, minor 3): the cashier is the uploader, so "only the cashier holds it" no longer exists: holds it (clean) or a supervisor
      const had = cart.approvals.discount;
      if (!approval && had && had.by !== cashierMemberId && m.pct.lte(had.pct)) return { ok: true, review: true };
      if (!approval || !(await canApprove(approval.approverMemberId, "sales.discount.approve"))) return revert({ ok: false, reason: "APPROVAL_REQUIRED", ...(below.length > 0 ? { below } : {}) });
      if (!(await takeOver(approval.approverMemberId))) return revert({ ok: false, reason: "APPROVER_BOTH" });
      // T009: the same right covers both limits: the approver was shown the lines below their lowest price with the discount
      if (below.length > 0) cart.approvals.min = { by: approval.approverMemberId, nets: netsOf(below) };
      cart.approvals.discount = { by: approval.approverMemberId, pct: m.pct.toString(), review: true };
      return { ok: true, review: true };
    },

    /** A supervisor approves the credit the last checkout asked for (CREDIT_APPROVAL_REQUIRED). The caller has checked the PIN. */
    async approveCredit(approverMemberId: string): Promise<{ ok: true } | { ok: false; reason: "APPROVAL_REQUIRED" | "APPROVER_BOTH" }> {
      if (!cart.customerId || pendingCredit === null || !(await canApprove(approverMemberId, "sales.credit.override"))) {
        return { ok: false, reason: "APPROVAL_REQUIRED" };
      }
      if (!(await takeOver(approverMemberId))) return { ok: false, reason: "APPROVER_BOTH" };
      cart.approvals.credit = { by: approverMemberId, customerId: cart.customerId, amount: pendingCredit, review: true };
      return { ok: true };
    },

    /** T009: the lines that sell for less than their item's lowest price as the cart stands (none when it cannot be totalled). */
    async belowMinimum(): Promise<BelowMin[]> {
      try {
        return await belowMin(compute());
      } catch (e) {
        if (e instanceof ArithmeticError) return [];
        throw e;
      }
    },

    /** T009: a supervisor agrees to the lines below their lowest price as they stand (MIN_PRICE_APPROVAL_REQUIRED). The caller has checked the PIN. */
    async approveMinPrice(approverMemberId: string): Promise<{ ok: true } | { ok: false; reason: "APPROVAL_REQUIRED" | "APPROVER_BOTH" }> {
      if (!(await canApprove(approverMemberId, "sales.discount.approve"))) return { ok: false, reason: "APPROVAL_REQUIRED" };
      const below = await belowMin(compute());
      if (!(await takeOver(approverMemberId))) return { ok: false, reason: "APPROVER_BOTH" };
      cart.approvals.min = { by: approverMemberId, nets: netsOf(below) };
      return { ok: true };
    },

    /** Parks the cart on the device (never uploaded) and starts an empty one; after any add still being looked up. */
    hold(): Promise<string> {
      return serial(holdNow);
    },

    /** A parked cart back in the till; holdCurrent: the cart on screen is parked first when it has lines (in the same turn of the queue). */
    resume(id: string, opts: { holdCurrent?: boolean } = {}): Promise<void> {
      return serial(async () => {
        if (opts.holdCurrent && cart.lines.length > 0) await holdNow();
        const h = await db.held.get(id);
        if (!h) throw new PosError("NOT_FOUND");
        cart = normalize(h.cart as Partial<Cart>);
        // a cart parked by another member (or by an older build, which did not record who): its approvals were given to that member's sale
        // and never carry over to this one (round 1, minor 2); checkout asks again
        if (h.member !== cashierMemberId) cart.approvals = {};
        await db.held.delete(id);
      });
    },

    /** Empties the cart (after any add still being looked up). */
    clear(): Promise<void> {
      return serial(async () => {
        cart = emptyCart();
      });
    },

    /** Resolves when every change already asked for (adds, restore, hold…) has been applied. */
    settled: (): Promise<void> => serial(async () => {}),

    /** The dollar rate the cart's lines use (null = none yet): a card's dollar price follows it. */
    rate: (): Dec | null => cart.rate,

    canSellOnCredit,

    /**
     * What the pay dialog settles against, exactly as checkout will: the cart's total, the dollar rate checkout would use (the cart's,
     * else the cached one) and the rounding step. null = the cart cannot be totalled (a discount above its amount).
     */
    async paymentContext(): Promise<PayContext | null> {
      let t: ArithResult;
      try {
        t = compute();
      } catch (e) {
        if (e instanceof ArithmeticError) return null;
        throw e;
      }
      const rate = cart.rate ? new Decimal(cart.rate) : await usdRate();
      return { total: t.total, rate: rate ? rate.toString() : null, step: await roundingStep() };
    },

    /** The pay dialog's live preview of these fields (payment.ts previewPayment over paymentContext): what checkout will settle. */
    async previewPayment(form: PayForm): Promise<PaymentPreview | null> {
      const ctx = await this.paymentContext();
      return ctx ? previewPayment(form, ctx) : null;
    },

    /**
     * The discount the cashier gives alone (M2): the branch limit, and whether they may go above it themselves (sales.discount.approve).
     */
    async discountLimit(): Promise<{ pct: Dec; free: boolean }> {
      return { pct: (await maxDiscountPct()).toString(), free: (await rights("sales.discount.approve")).cashier };
    },

    /**
     * The cash counted at this terminal's last shift close on this device (M6, owner decision 6): the newest close in the outbox (the
     * device's database belongs to one terminal; synced rows are kept 30 days). null = none on this device (a new device, a cleared
     * storage, or a close older than that).
     */
    async lastCloseCount(): Promise<Dec | null> {
      const rows = await db.outbox.filter((r) => r.kind === "shift_close" && r.status !== "discarded").toArray();
      const last = rows.map((r) => r.doc as PosShiftCloseDoc).sort((a, b) => b.closed_at.localeCompare(a.closed_at))[0];
      return last ? last.counted_cash : null;
    },

    /** The cashier may type the price of a line the device has none for (pos.price.override). */
    async mayTypePrice(): Promise<boolean> {
      return (await rights("pos.price.override")).cashier;
    },

    /**
     * Saves the sale: the invoice and the next number in one transaction, then prints. payments: what the customer handed
     * over (SDG cash may exceed the total: the change is change_due; dollars cash: the change in SDG is
     * round_to_step(USD x rate - the rest), as the server computes it at the rate sent as rate_used).
     */
    async checkout(payments: PosPayment[]): Promise<PosInvoice> {
      if (inFlight) throw new PosError("BUSY"); // one checkout at a time: a second call never saves the same cart twice (E3-M1)
      inFlight = true;
      try {
        return await serial(() => checkoutOnce(payments));
      } finally {
        inFlight = false;
      }
    },

    // ---------------------------------------------------------------- the drawer (TRD 04 §6)
    currentShift: openShift,

    async openShift(openingCash: Dec): Promise<PosShiftDoc> {
      if (!AMOUNT.test(openingCash)) throw new PosError("INVALID_AMOUNT");
      if (await getBlocked(db)) throw new PosError("BLOCKED");
      await assertSeller();
      return db.transaction("rw", [db.shifts, db.outbox, db.meta], async () => {
        if (await openShift()) throw new PosError("SHIFT_OPEN");
        const at = now();
        const doc: PosShiftDoc = { client_uuid: uuidv7(at.getTime()), cashier_member_id: cashierMemberId, opened_at: at.toISOString(), opening_cash: fix2(new Decimal(openingCash)) };
        await db.shifts.put({ ...doc, status: "open" });
        await addOutbox(db, "shift", doc.client_uuid, doc);
        return doc;
      });
    },

    /** The accounts a drawer movement may name (bootstrap cash_counters). */
    cashCounters: async (): Promise<CashCounter[]> => (await getMeta<CashCounter[]>(db, "cashCounters")) ?? [],

    /** Cash in or out of the drawer, against an expense account or another cash box of the bootstrap's list (required, E2-I3). */
    async cashMovement(kind: "in" | "out", amount: Dec, counterAccountId: string, reason?: string): Promise<PosCashMovementDoc> {
      if (!AMOUNT.test(amount) || new Decimal(amount).lte(0)) throw new PosError("INVALID_AMOUNT");
      const counters = (await getMeta<CashCounter[]>(db, "cashCounters")) ?? [];
      if (!counterAccountId || !counters.some((c) => c.account_id === counterAccountId)) throw new PosError("COUNTER_REQUIRED");
      await assertSeller();
      return db.transaction("rw", [db.shifts, db.outbox, db.meta], async () => {
        const shift = await openShift();
        if (!shift) throw new PosError("NO_SHIFT");
        if (shift.cashier_member_id !== cashierMemberId) throw new PosError("SHIFT_FOREIGN");
        const at = now();
        const doc: PosCashMovementDoc = {
          client_uuid: uuidv7(at.getTime()), shift_client_uuid: shift.client_uuid, kind, amount: fix2(new Decimal(amount)),
          counter_account_id: counterAccountId, ...(reason ? { reason } : {}), created_at: at.toISOString(),
        };
        await addOutbox(db, "cash_movement", doc.client_uuid, doc);
        return doc;
      });
    },

    /** The expected cash from the device's own documents (the server computes it again, TRD 04 §6), and the close. */
    async closeShift(counted: Dec): Promise<PosShiftCloseDoc & { difference: Dec }> {
      if (!AMOUNT.test(counted)) throw new PosError("INVALID_AMOUNT");
      await assertSeller();
      return db.transaction("rw", [db.shifts, db.outbox, db.meta], async () => {
        const shift = await openShift();
        if (!shift) throw new PosError("NO_SHIFT");
        if (shift.cashier_member_id !== cashierMemberId) throw new PosError("SHIFT_FOREIGN");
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

  async function checkoutOnce(payments: PosPayment[]): Promise<PosInvoice> {
    if (cart.lines.length === 0) throw new PosError("EMPTY_CART");
    const at = now();
    await assertCanSell(at);
    await assertSeller();
    const unpriced = cart.lines.find((l) => l.needs_price);
    if (unpriced) throw new PosError("PRICE_REQUIRED", unpriced.name_ar);
    if (cart.lines.some((l) => l.needs_weight)) throw new PosError("WEIGHT_REQUIRED");
    let t: ArithResult;
    try {
      t = compute();
    } catch (e) {
      if (e instanceof ArithmeticError) throw new PosError("DISCOUNT_EXCEEDS");
      throw e;
    }
    const total = new Decimal(t.total);

    // the payments: the rules the pay dialog previews (payment.ts settlePayments), at the rate the cashier was shown: the one the cart's
    // USD prices were converted at, else the cached one (owner decision: sent as rate_used; the server posts at it and reviews a rate
    // older than 48 hours)
    const usd = payments.filter((p) => p.method === "cash_usd");
    const needsRate = usd.length > 0 || cart.lines.some((l) => l.usd_priced);
    const rate = needsRate ? (cart.rate ? new Decimal(cart.rate) : await usdRate()) : null;
    if (!rate && cart.lines.some((l) => l.usd_priced)) throw new PosError("RATE_MISSING");
    const settled = settlePayments(total, payments, rate, await roundingStep());
    if (!settled.ok) throw new PosError(settled.code);
    const { change, credit } = settled;

    // the approvals, judged on the final cart (an approval of a discount since removed is not sent: E3-M16)
    let approver: string | null = null;
    const dm = await discountMeasure(t);
    if (dm.need) {
      const r = await rights("sales.discount.approve");
      const d = cart.approvals.discount;
      if (r.clean) delete cart.approvals.discount;
      else if (d && d.by !== cashierMemberId && dm.pct.lte(new Decimal(d.pct).plus("0.01")) && (await canApprove(d.by, "sales.discount.approve"))) approver = d.by;
      else throw new PosError("APPROVAL_REQUIRED");
    } else delete cart.approvals.discount;

    // T009: the lowest price, judged as the server will: the same right as the discount's
    const below = await belowMin(t);
    if (below.length > 0 && !(await rights("sales.discount.approve")).clean) {
      const a = cart.approvals.min;
      if (a && minAgreed(below) && (approver === null || approver === a.by) && (await canApprove(a.by, "sales.discount.approve"))) approver = a.by;
      else throw new PosError("MIN_PRICE_APPROVAL_REQUIRED");
    } else delete cart.approvals.min;

    if (credit.gt(0)) {
      if (!cart.customerId) throw new PosError("CREDIT_CASH_CUSTOMER");
      const c = await canSellOnCredit(cart.customerId, credit.toString());
      if (!c.ok && c.reason !== "LIMIT") throw new PosError(c.reason === "NOT_CACHED" ? "CREDIT_NOT_CACHED" : "CREDIT_CASH_CUSTOMER");
      if (!c.ok) {
        const r = await rights("sales.credit.override");
        const a = cart.approvals.credit;
        if (r.clean) delete cart.approvals.credit;
        else if (a && a.customerId === cart.customerId && credit.lte(a.amount) && (approver === null || approver === a.by)
                 && (await canApprove(a.by, "sales.credit.override"))) approver = a.by;
        else {
          pendingCredit = fix2(credit);
          throw new PosError("CREDIT_APPROVAL_REQUIRED");
        }
      } else delete cart.approvals.credit;
    } else delete cart.approvals.credit;

    const terminal = await getMeta<PosCommon["terminal"]>(db, "terminal");
    if (!terminal) throw new PosError("NOT_FOUND");
    const shift = await openShift();
    if (!shift) throw new PosError("NO_SHIFT");
    if (shift.cashier_member_id !== cashierMemberId) throw new PosError("SHIFT_FOREIGN");
    const rateRow = rate ? await db.rates.get("USD") : undefined;
    const key = uuidv7(at.getTime());
    const snapshot = structuredClone(cart);
    // M7 (fix round 1): the buyer as the receipt prints him, from the cache NOW (a reprint never reads newer data); kept on the device only.
    // T7-A5: a customer no longer in the cache is kept as the cart showed him when he was chosen
    const buyer = snapshot.customerId ? await db.customers.get(snapshot.customerId) : undefined;
    const printedCustomer: PrintedCustomer | null = !snapshot.customerId ? null : buyer ? shownCustomer(buyer) : (snapshot.customerShown ?? null);
    // T7-A1: the seller as the receipt prints it, from the cached company NOW (no network); kept on the device only
    const printedSeller = sellerOf(await getMeta<PosCommon["company"]>(db, "company"));
    const invoice = await commitNumbered<PosInvoice>(db, (counter) => ({
      key,
      doc: {
        client_uuid: key,
        number: invoiceNumber(terminal.code, counter),
        shift_client_uuid: shift.client_uuid,
        cashier_member_id: cashierMemberId,
        ...(approver ? { approver_member_id: approver } : {}),
        client_created_at: at.toISOString(),
        customer_id: snapshot.customerId,
        currency: "SDG",
        ...(rate ? { rate_used: { USD: rate.toString(), effective_at: rateRow?.effective_at ?? at.toISOString() } } : {}),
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
        printedCustomer,
        ...(printedSeller ? { printedSeller } : {}),
      },
      extra: { customerId: snapshot.customerId, ...(credit.gt(0) ? { credit: fix2(credit) } : {}) },
    }));
    lastFlags = reviewFlags();
    cart = emptyCart();
    pendingCredit = null;
    if (print) {
      try {
        await print(invoice);
      } catch {
        // the sale is saved; the cashier can print it again (the last receipt)
      }
    }
    return invoice;
  }
}

export type PosClient = ReturnType<typeof createPosClient>;
