"use client";

import { useLocale, useTranslations } from "next-intl";
import dynamic from "next/dynamic";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { KeyboardEvent as ReactKeyboardEvent, ReactNode } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Link } from "@/components/ui/Link";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { DescriptionList, List, ListItem } from "@/components/ui/List";
import { Dialog } from "@/components/ui/Dialog";
import { ConnectionBar, KeyHint, LastSaleDisplay, PosNoticeButton, PosNotices, PosOutLink, PosPanel, PosSellArea, PosShell, PosStatusLine, TotalDisplay } from "@/components/ui/Pos";
import { PosCartFoot, PosCartHead, PosCartLines, PosMobileBar, PosPayBar, PosUndo } from "@/components/ui/PosCart";
import type { PosLineView, Via } from "@/components/ui/PosCart";
import type { PosGridHandle } from "@/components/ui/PosCatalog";
import { Heading, Text } from "@/components/ui/text";
import { closedHref } from "@/lib/actions/closed-session";
import { createPosClient, heldSummary, normalizeDigits, PosError } from "@/pos/client-service";
import type { PayContext } from "@/pos/payment";
import { whatsappHref } from "@/pos/share";
import type { BelowMin, CartLine, RemovedLine, ReviewFlag } from "@/pos/client-service";
import Decimal from "decimal.js";
import { catalogIndex, displayName, filterCards, searchCards } from "@/pos/catalog";
import type { CatalogCard, CatalogFilter, QuickButtonRow } from "@/pos/catalog";
import { getMeta, ITEMS_AT } from "@/pos/local-repository";
import { scanMayTakeFocus } from "./scan-focus";
import { cachedLogo } from "@/pos/logo-cache";
import { printHtml } from "@/pos/print/print-frame";
import { money, qty as fmtQty, receiptBuyer, receiptFooter, receiptSeller } from "@/pos/print/receipt-core";
import type { ReceiptData, ReceiptLabels } from "@/pos/print/receipt-core";
import { receipt58 } from "@/pos/print/receipt58";
import { receipt80 } from "@/pos/print/receipt80";
import type { Terminal, TerminalStatus } from "@/pos/terminal";
import type { CashCounter, Dec, HeldCart, LocalCustomer, LocalItem, LocalShift, LocalUser, PosCommon, PosInvoice, PosPayment, ServerCategory, ServerPermission, ServerUnit } from "@/pos/types";
import { markAutoReload, mayAutoReload, AFTER_SALE_MS } from "@/pos/reload-guard";
import { zReport } from "@/pos/z-report";
import type { ZReport } from "@/pos/z-report";
import { useMemberLabel } from "./member-label";
import { ParkedMovements } from "./PosParked";
import { connectionState } from "./connection-state";
import { receiptWidth } from "./receipt-width";
import { ApproveDiscount, CashDialog, CloseShiftDialog, CustomerDialog, DiscountDialog, OpenShiftDialog, PayDialog, SyncIssuesDialog, UnitsDialog, ZDialog } from "./PosDialogs";
import { PosBrowser, unitName } from "./PosBrowser";
import type { PosCatalogData } from "./PosBrowser";

type Open = null | "pay" | "discount" | "customer" | "cash" | "close" | "held" | "issues" | "handover" | "units" | "clear" | "notices";
// the hand-over dialog is opened once a shift: its own chunk, loaded when the cashier asks for it
const HandOverDialog = dynamic(() => import("./PosHandOver").then((m) => m.HandOverDialog));
type Pending = { kind: "discount"; lineId: string | null; pct: string; below: BelowMin[] } | { kind: "credit"; payments: PosPayment[] } | { kind: "minPrice"; payments: PosPayment[]; below: BelowMin[] };
const DAY = 86_400_000;
const SEARCH_MS = 150; // the live filter waits this long after the last key (a scanner's burst never filters per digit)
const UNDO_MS = 8000; // how long «تراجع» stays after a removal
const FLASH_MS = 1200;
const GRACE = 3 * DAY;
/** input types a key typed into is not text (a redirect to the scan field is right there) */
const NOT_TEXT = new Set(["button", "checkbox", "radio", "submit", "reset", "range", "color", "file", "image"]);
/** the focus is in a control that takes typed text: a key typed there stays there */
function takesText(el: Element | null): boolean {
  if (!(el instanceof HTMLElement)) return false;
  if (el.isContentEditable || el.tagName === "TEXTAREA" || el.tagName === "SELECT") return true;
  return el.tagName === "INPUT" && !NOT_TEXT.has((el as HTMLInputElement).type);
}

export function PosTill({ terminal, status, cashierMemberId, onSignOut, startWithHandOver = false, seedCart }: {
  /** O41: the till's cashier is the account signed in on the device; onSignOut signs that account out (false = it failed) */
  terminal: Terminal; status: TerminalStatus; cashierMemberId: string; onSignOut: () => Promise<boolean>;
  /** opened from the lock's «اخرج لتدخل بحساب آخر» (round 1, D1): the hand-over at once */
  startWithHandOver?: boolean;
  /** the design preview (/design/pos) puts sample lines in the cart once; the real till never passes it */
  seedCart?: (pos: ReturnType<typeof createPosClient>) => Promise<void>;
}) {
  const t = useTranslations("pos");
  const locale = useLocale();
  const db = terminal.db;
  const memberLabel = useMemberLabel();
  const scanRef = useRef<HTMLInputElement>(null);
  const namesRef = useRef<Record<string, string>>({});
  const [, setVersion] = useState(0);
  const bump = () => setVersion((v) => v + 1);
  /** the status line under the scan field (read politely); warn = a refusal, shown in the danger colour */
  const [status_, setStatus] = useState<{ text: string; warn: boolean }>({ text: "", warn: false });
  const setMessage = (text: string) => setStatus({ text, warn: false });
  const refuse = (text: string) => setStatus({ text, warn: true });
  const [open, setOpen] = useState<Open>(startWithHandOver ? "handover" : null);
  const [approval, setApproval] = useState<Pending | null>(null);
  const [shift, setShift] = useState<LocalShift | null | undefined>(undefined);
  const [z, setZ] = useState<ZReport | null>(null);
  const [selected, setSelected] = useState<string | null>(null);
  const [catalog, setCatalog] = useState<PosCatalogData>({ items: [], categories: null, units: [], stock: [] });
  const [prices, setPrices] = useState<Record<string, Dec | null>>({});
  const [query, setQuery] = useState("");
  const [filter, setFilter] = useState<CatalogFilter>({ kind: "all" });
  const [unitsItem, setUnitsItem] = useState<LocalItem | null>(null);
  /** the line just added or changed: scrolled into view and marked for a moment */
  const [flash, setFlash] = useState<string | null>(null);
  /** the last removal, for «تراجع»; focus = removed from the keyboard (the undo button takes the focus) */
  const [undo, setUndo] = useState<{ removed: RemovedLine; name: string; focus: boolean } | null>(null);
  /** a refused quantity / price, under its line */
  const [lineErrors, setLineErrors] = useState<Record<string, string>>({});
  const [focusGrid, setFocusGrid] = useState(false);
  const gridRef = useRef<PosGridHandle>(null);
  /** the last pointer: after a touch the scan field is not focused again (that would open the phone's keyboard) */
  const lastPointer = useRef<string>("mouse");
  const searchTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const [held, setHeld] = useState<HeldCart[]>([]);
  /** the sale just made (H3): shown in the total's place until the next item; phone = its customer's, for WhatsApp (H5) */
  const [lastSale, setLastSale] = useState<{ invoice: PosInvoice; phone: string | null } | null>(null);
  const [lastSaleAt, setLastSaleAt] = useState<number | null>(null);
  /** the last invoice of this till: «أعد طباعة آخر فاتورة» stays in the drawer panel after the last-sale panel goes (review M-c) */
  const [lastInvoice, setLastInvoice] = useState<PosInvoice | null>(null);
  /** the sale's customer (not the cash customer): its name under the total, its balance and limit for «آجل» */
  const [customer, setCustomerState] = useState<LocalCustomer | null>(null);
  /** what the pay dialog settles against (read from the cart as checkout reads it, when the dialog opens) */
  const [payCtx, setPayCtx] = useState<PayContext | null>(null);
  /** the discount dialog's target (null = the whole invoice) and the cashier's limit */
  const [discountFor, setDiscountFor] = useState<string | null>(null);
  const [discountLimit, setDiscountLimit] = useState<{ pct: string; free: boolean } | null>(null);
  const [cashKind, setCashKind] = useState<"in" | "out">("out");
  /** the count of this terminal's last close on the device, offered as the next opening cash (M6) */
  const [lastClose, setLastClose] = useState<string | null>(null);
  /** the shift was closed as the hand-over's first step: the hand-over comes back once the Z report is closed */
  const [handingOver, setHandingOver] = useState(startWithHandOver);
  const [info, setInfo] = useState<{ users: LocalUser[]; counters: CashCounter[]; terminal?: PosCommon["terminal"]; company?: PosCommon["company"]; branch?: PosCommon["branch"];
    subscriptionEndsAt?: string | null; rateAt?: string; quick: QuickButtonRow[] }>({ users: [], counters: [], quick: [] });

  const labels: ReceiptLabels = useMemo(() => ({
    invoice: t("receipt.invoice"), date: t("receipt.date"), cashier: t("receipt.cashier"), customer: t("receipt.customer"), qty: t("receipt.qty"),
    price: t("receipt.price"), total: t("receipt.total"), subtotal: t("receipt.subtotal"), discount: t("receipt.discount"), tax: t("receipt.tax"),
    change: t("receipt.change"), scan: t("receipt.scan"), thanks: t("receipt.thanks"), currency: t("currency"),
    taxNumber: t("receipt.taxNumber"), commercialRegistration: t("receipt.commercialRegistration"),
    customerTaxNumber: t("receipt.customerTaxNumber"), customerCommercialRegistration: t("receipt.customerCommercialRegistration"),
    methods: { cash: t("methods.cash"), bank: t("methods.bank"), credit: t("methods.credit"), cash_usd: t("methods.cash_usd") },
  }), [t]);

  const receiptOf = useCallback(async (invoice: PosInvoice): Promise<ReceiptData> => {
    const [company, branch, users, customer, logo] = await Promise.all([
      getMeta<PosCommon["company"]>(db, "company"), getMeta<PosCommon["branch"]>(db, "branch"), db.users.toArray(),
      // M7 / T7-A5: read only when the invoice kept no buyer (an older build: undefined; not cached at the sale: null), for his name only
      invoice.customer_id && !invoice.printedCustomer ? db.customers.get(invoice.customer_id) : undefined,
      cachedLogo(db), // Task 6: the device's copy (printed offline too); null = none, or a value that is not a safe image
    ]);
    const lang = document.documentElement.lang === "en" ? "en" : "ar";
    // M7 (fix round 1): the buyer the invoice kept at the sale (a reprint never prints newer data), else the cache
    const buyer = receiptBuyer(invoice, customer);
    // T7-A1: the seller the invoice kept at the sale (a reprint never prints a profile filled or changed later); an older invoice: the
    // cached company's name only
    const seller = receiptSeller(invoice, company, lang);
    const when = new Intl.DateTimeFormat("en-GB", { timeZone: company?.timezone ?? "Africa/Khartoum", dateStyle: "short", timeStyle: "short" })
      .format(new Date(invoice.client_created_at));
    return {
      invoice, company: seller.company, branch: { name: branch?.name_ar ?? "", address: branch?.address ?? null, phone: branch?.phone ?? null },
      cashier: memberLabel(users.find((u) => u.member_id === invoice.cashier_member_id)), customer: buyer.customer,
      names: { ...namesRef.current }, shareUrl: `${window.location.origin}/share/${invoice.share_token}`, printedAt: when, labels,
      lang, logo,
      // M3 / T7-A1: the legal identity kept on the invoice at the sale (null for an older invoice: the name only)
      identity: seller.identity,
      // M7: the buyer's tax number and registration as the invoice kept them at the sale (an older local invoice: the device's cache now);
      // the server keeps its own snapshot at the upload
      customerIdentity: buyer.customerIdentity,
    };
  }, [db, labels, memberLabel]);

  const printInvoice = useCallback(async (invoice: PosInvoice) => {
    const data = await receiptOf(invoice);
    const [receipt, branch, legacy] = await Promise.all([db.settings.get("receipt"), db.settings.get("branch"), db.settings.get("receipt_width")]);
    const width = receiptWidth({ receipt: receipt?.value, branch: branch?.value, receipt_width: legacy?.value });
    const printed = { ...data, footer: receiptFooter(receipt?.value) };
    await printHtml(width === 58 ? receipt58(printed) : receipt80(printed));
  }, [db, receiptOf]);

  const pos = useMemo(() => createPosClient({ db, cashierMemberId, print: printInvoice }), [db, cashierMemberId, printInvoice]);

  /**
   * The scan field takes the focus again (the scanner types there). Not after a touch, which would open the phone's keyboard, unless
   * force (F1).
   */
  const focusScan = (force = false) => {
    const from = typeof document === "undefined" ? null : document.activeElement;
    return setTimeout(() => {
      const now = document.activeElement;
      if (!scanMayTakeFocus({ force, touch: lastPointer.current === "touch", from, now, scan: scanRef.current, nowTakesText: takesText(now) })) return;
      scanRef.current?.focus();
      if (force) scanRef.current?.select();
    }, 30);
  };
  useEffect(() => {
    const h = (e: PointerEvent) => { lastPointer.current = e.pointerType || "mouse"; };
    window.addEventListener("pointerdown", h, true);
    return () => window.removeEventListener("pointerdown", h, true);
  }, []);

  /**
   * A typed character with the focus on no text field (a card tapped on a touchscreen till, the page after a dialog closed by touch):
   * the scan field takes the focus before the key is delivered, so the key, and a barcode scanner's whole code and its Enter, land there.
   * The text already in the field is selected, so the scan replaces it. Only printable keys: Enter or Space on a focused card still press
   * the card, the arrows still move between cards, and no soft keyboard opens until a key is actually typed.
   */
  const redirect = useRef<(e: KeyboardEvent) => void>(() => {});
  redirect.current = (e: KeyboardEvent) => {
    if (e.key.length !== 1 || e.key === " " || e.ctrlKey || e.metaKey || e.altKey || e.isComposing) return;
    const field = scanRef.current;
    if (!field || field.disabled || !shift || open || approval || z || document.querySelector("dialog[open]")) return;
    const a = document.activeElement;
    if (a === field || takesText(a)) return;
    field.focus({ preventScroll: true });
    field.select();
  };
  useEffect(() => {
    const h = (e: KeyboardEvent) => redirect.current(e);
    window.addEventListener("keydown", h, true);
    return () => window.removeEventListener("keydown", h, true);
  }, []);

  // the cached reference data the screen shows (read again whenever a bootstrap or delta changed it)
  const dataVersion = status.dataVersion;
  // review M1: the items are read again only when they changed (a bootstrap, or a delta that carried items: the ITEMS_AT stamp); a
  // device without the stamp yet (an older cache) reads them every time, as before
  const itemsStamp = useRef<{ stamp: unknown; items: LocalItem[] } | null>(null);
  useEffect(() => {
    void (async () => {
      const [users, term, company, branch, ends, rate, quick, current, counters, stamp, categories, units, stock] = await Promise.all([
        db.users.toArray(), getMeta<PosCommon["terminal"]>(db, "terminal"), getMeta<PosCommon["company"]>(db, "company"),
        getMeta<PosCommon["branch"]>(db, "branch"), getMeta<string | null>(db, "subscriptionEndsAt"), db.rates.get("USD"),
        db.quickButtons.orderBy("position").toArray(), pos.currentShift(), pos.cashCounters(),
        getMeta<string>(db, ITEMS_AT), getMeta<ServerCategory[] | null>(db, "categories"), getMeta<ServerUnit[]>(db, "units"), db.stock.toArray(),
      ]);
      const kept = itemsStamp.current;
      const items = kept && stamp !== undefined && kept.stamp === stamp ? kept.items : await db.items.toArray();
      itemsStamp.current = { stamp, items };
      setInfo((i) => ({ ...i, users, counters, terminal: term, company, branch, subscriptionEndsAt: ends, rateAt: rate?.effective_at, quick }));
      setCatalog({ items, categories: categories ?? null, units: units ?? [], stock });
      setShift(current ?? null);
      setHeld(await db.held.toArray());
    })();
  }, [db, pos, dataVersion]);

  useEffect(() => {
    if (shift) focusScan();
    if (shift === null) void pos.lastCloseCount().then(setLastClose);
  }, [shift, pos]);

  // the design preview's sample cart (once)
  const seeded = useRef(false);
  useEffect(() => {
    if (!seedCart || seeded.current) return;
    seeded.current = true;
    void seedCart(pos).then(() => {
      for (const l of pos.lines()) namesRef.current[l.item_unit_id] = l.name_ar;
      bump();
    });
  }, [seedCart, pos]);

  // what each card costs now, as a new line would get it: the cart's price list (its customer's) and its dollar rate (the rate the cart's
  // dollar lines use, else the cached one: it changes with the first dollar line, and after a sale, a hold, a resume or emptying the cart)
  // review M1: after a sync the catalogue is priced again only when what prices it changed (the items, the price list, the rate the
  // cards use, the rounding step: pricingKey), not on every data bump
  const customerId = pos.customerId();
  const cartRate = pos.rate();
  const [pricingKey, setPricingKey] = useState<string | null>(null);
  useEffect(() => {
    let live = true;
    void pos.pricingKey().then((k) => { if (live) setPricingKey(k); });
    return () => { live = false; };
  }, [pos, customerId, cartRate, dataVersion]);
  useEffect(() => {
    if (pricingKey === null) return;
    let live = true;
    void pos.catalogPrices(catalog.items).then((p) => { if (live) setPrices(p); });
    return () => { live = false; };
  }, [pos, catalog.items, pricingKey]);

  // T009: the lines below their lowest price, measured again whenever the cart, its rate or the items changed
  const [below, setBelow] = useState<{ lines: BelowMin[]; own: boolean }>({ lines: [], own: false });
  const cartKey = pos.lines().map((l) => `${l.id}:${l.qty}:${l.unit_price}:${l.discount}`).join("|") + `|${pos.headerPct() ?? ""}`;
  useEffect(() => {
    let live = true;
    void Promise.all([pos.belowMinimum(), pos.discountLimit()]).then(([ls, limit]) => {
      if (live) setBelow((x) => (ls.length === 0 && x.lines.length === 0 ? x : { lines: ls, own: limit.free }));
    });
    return () => { live = false; };
  }, [pos, cartKey, cartRate, dataVersion]);

  useEffect(() => {
    if (!flash) return;
    const timer = setTimeout(() => setFlash(null), FLASH_MS);
    return () => clearTimeout(timer);
  }, [flash]);

  useEffect(() => {
    if (!focusGrid) return;
    gridRef.current?.focusFirst();
    setFocusGrid(false);
  }, [focusGrid, query]);

  const lines = pos.lines();
  let totals = null;
  try {
    totals = pos.totals();
  } catch {
    totals = null;
  }

  const itemsById = useMemo(() => new Map(catalog.items.map((i) => [i.id, i])), [catalog.items]);
  // the catalogue prepared once per load: sorted by name, search keys computed (a search then only compares strings)
  const index = useMemo(() => catalogIndex(catalog.items, locale), [catalog.items, locale]);
  /** a line's name in the screen's language (the receipt keeps the Arabic name), with its unit when it is not the base unit */
  const lineName = (l: CartLine) => {
    const item = itemsById.get(l.item_id);
    const name = item ? displayName(item, locale) : l.name_ar;
    const iu = item?.units.find((u) => u.id === l.item_unit_id);
    return iu && iu.unit_id !== item?.base_unit_id ? `${name} (${unitName(catalog.units, iu.unit_id, locale)})` : name;
  };

  const dropError = (id: string) => setLineErrors((x) => {
    if (!(id in x)) return x;
    const n = { ...x };
    delete n[id];
    return n;
  });

  const remember = (l: CartLine | null) => {
    if (l) {
      namesRef.current[l.item_unit_id] = l.name_ar;
      setSelected(l.id);
    }
  };

  /** a line was added (or took one more): it is selected, scrolled into view and marked; the status says what and how many */
  function added(line: CartLine) {
    setLastSale(null);
    remember(line);
    setFlash(line.id);
    dropError(line.id);
    setMessage(t("cart.added", { name: lineName(line), qty: fmtQty(line.qty) }));
    bump();
  }

  /**
   * The search text comes back after a code that sold nothing (or matched several names), selected: the cards show what it matches, it
   * can be corrected, and the next scan replaces it. Not when the next scan is already being typed into the field.
   */
  function keepSearch(raw: string) {
    if (searchTimer.current) clearTimeout(searchTimer.current);
    const field = scanRef.current;
    if (field && field.value === "") {
      field.value = raw;
      if (document.activeElement === field) field.select();
    }
    setQuery(raw);
  }

  function onSearchInput(value: string) {
    if (searchTimer.current) clearTimeout(searchTimer.current);
    searchTimer.current = setTimeout(() => setQuery(value), SEARCH_MS);
  }

  /**
   * Enter in the scan field (a scanner, or a typed code / name). Added at once only for a barcode or an exact item code; a name (or part of
   * a code) never adds: the cards show what matches, and ArrowDown moves into them. The field was emptied on Enter already (onScanKey), so a
   * scanner's next code never runs into this one.
   */
  async function scan(raw: string) {
    const code = normalizeDigits(raw.trim());
    if (!code) return;
    let line: CartLine | null;
    try {
      line = await pos.addByBarcode(code);
    } catch (e) {
      // an item with no price, for a cashier who may not type one (owner decision 1): refused with where the price is set; T009: one not for sale
      if (e instanceof PosError && (e.code === "NO_PRICE" || e.code === "NOT_FOR_SALE")) {
        // the item's name in the screen's language (review M-f)
        const item = e.itemId ? itemsById.get(e.itemId) : undefined;
        return refuse(t(`errors.${e.code}`, { name: item ? displayName(item, locale) : e.detail ?? "" }));
      }
      throw e;
    }
    if (line) {
      added(line);
      return;
    }
    const exact = await db.items.where("code").equalsIgnoreCase(code).first();
    const found = searchCards(filterCards(index, { quick: [], filter: { kind: "all" } }), code, index);
    const byCode = exact && exact.is_active ? exact : found.filter((x) => x.rank === 0).length === 1 ? found[0].card.item : null;
    if (byCode) {
      if (!(await pick(byCode))) keepSearch(raw);
      return;
    }
    keepSearch(raw);
    if (found.length === 0) {
      setMessage(t("notFound", { code }));
      return;
    }
    setFilter({ kind: "all" });
    setMessage(t("browser.matches", { count: found.length }));
  }

  /** One of an item's unit, from a card, a quick button or the unit choice (no barcode needed). true = added. */
  async function pick(item: LocalItem, unitId?: string): Promise<boolean> {
    let line: CartLine | null;
    try {
      line = await pos.addItem(item.id, unitId ?? null);
    } catch (e) {
      if (e instanceof PosError && (e.code === "NO_PRICE" || e.code === "NOT_FOR_SALE")) {
        refuse(t(`errors.${e.code}`, { name: displayName(item, locale) }));
        return false;
      }
      throw e;
    }
    if (!line) {
      // the item or that unit is no longer sellable on the device (made inactive, or the unit removed, by the last update)
      setMessage(t("browser.unavailable", { name: displayName(item, locale) }));
      return false;
    }
    added(line);
    // a weighed item tapped in: its quantity field takes the focus, so the weight is typed at once
    if (line.is_weighed && !line.weight_from_barcode) {
      setTimeout(() => document.getElementById(`pos-qty-${line.id}`)?.focus(), 60);
    }
    return true;
  }

  async function onCard(card: CatalogCard, via: "keyboard" | "mouse" | "touch") {
    await pick(card.item, card.unitId);
    // a mouse click: back to the scan field. Keyboard: stay on the card. Touch: stay too (no soft keyboard); a scanner's first key moves
    // the focus to the scan field (redirect)
    if (via === "mouse") focusScan();
  }

  function removeLine(l: CartLine, via: Via) {
    const removed = pos.removeLine(l.id);
    if (!removed) return;
    if (selected === l.id) setSelected(null);
    dropError(l.id);
    setUndo({ removed, name: lineName(l), focus: via === "keyboard" });
    setMessage(t("cart.removed", { name: lineName(l) }));
    bump();
    if (via === "pointer") focusScan();
  }

  async function restore() {
    if (!undo) return;
    const u = undo;
    setUndo(null);
    const r = await pos.restoreLine(u.removed);
    if (r.ok) {
      remember(r.line);
      setFlash(r.line.id);
      setMessage(t("cart.restored", { name: u.name }));
    } else {
      setMessage(t(r.reason === "rate" ? "cart.restoreFailedRate" : "cart.restoreFailed", { name: u.name }));
    }
    bump();
    focusScan();
  }

  function step(l: CartLine, delta: 1 | -1, via: Via) {
    const next = new Decimal(l.qty).plus(delta);
    // − at one (or below one, a weight): the line goes, with «تراجع»
    if (next.lte(0)) return removeLine(l, via);
    commitQty(l, next.toString());
    setFlash(l.id);
    if (via === "pointer") focusScan();
  }

  // a scan still reading IndexedDB: F12 / F4 pressed right after the scanner's Enter wait for it (the line is there when they act)
  const scanning = useRef<Promise<void>>(Promise.resolve());
  function onScanKey(e: ReactKeyboardEvent<HTMLInputElement>) {
    // ArrowDown: into the cards (the first one), with the search as typed so far
    if (e.key === "ArrowDown" && !e.altKey) {
      e.preventDefault();
      if (searchTimer.current) clearTimeout(searchTimer.current);
      setQuery(e.currentTarget.value);
      setFocusGrid(true);
      return;
    }
    if (e.key !== "Enter") return;
    e.preventDefault();
    const raw = e.currentTarget.value;
    // the field is emptied at once: a scanner's next code starts on an empty field even while this one is still being looked up
    e.currentTarget.value = "";
    if (searchTimer.current) clearTimeout(searchTimer.current);
    setQuery("");
    scanning.current = scan(raw).catch(() => {});
  }

  // keyboard: F1 search, F2 customer, F4 discount, F8 hold, F12 pay (PRD 04 §5.2)
  const keys = useRef<(e: KeyboardEvent) => void>(() => {});
  keys.current = (e: KeyboardEvent) => {
    if (!["F1", "F2", "F4", "F8", "F12"].includes(e.key) || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
    // the browser keeps its keys (help, devtools…) whenever the till does not act on them: in a dialog, before the shift opens (E4-M4)
    if (open || approval || z || !shift) return;
    e.preventDefault();
    if (e.key === "F1") focusScan(true);
    if (e.key === "F2") setOpen("customer");
    // a card tapped (or a scan) just before still being added: F4 / F12 act on the cart with it (pos.settled)
    const ready = () => scanning.current.then(() => pos.settled());
    if (e.key === "F4") void ready().then(() => { if (pos.lines().length > 0) void openDiscount(null); });
    if (e.key === "F8") void scanning.current.then(hold);
    if (e.key === "F12") void ready().then(() => { if (pos.lines().length > 0) void openPay(); });
  };
  useEffect(() => {
    const h = (e: KeyboardEvent) => keys.current(e);
    window.addEventListener("keydown", h);
    return () => window.removeEventListener("keydown", h);
  }, []);

  async function hold() {
    await pos.settled(); // a tap still being looked up belongs to this cart
    if (pos.lines().length === 0) return;
    await pos.hold();
    setUndo(null);
    setLineErrors({});
    setHeld(await db.held.toArray());
    setCustomerState(null);
    setMessage(t("held"));
    bump();
    focusScan();
  }

  async function resume(id: string) {
    await pos.settled();
    const swapped = pos.lines().length > 0;
    const time = heldTime(held.find((h) => h.id === id)?.saved_at);
    await pos.resume(id, { holdCurrent: true }); // the cart on screen (with any tap still being looked up) is parked first
    setUndo(null);
    setLineErrors({});
    setLastSale(null);
    for (const l of pos.lines()) namesRef.current[l.item_unit_id] = l.name_ar;
    const cid = pos.customerId();
    const c = cid ? await db.customers.get(cid) : undefined;
    setCustomerState(c && !c.is_cash_customer ? c : null);
    setHeld(await db.held.toArray());
    // M3: what happened to the cart that was on screen, in so many words
    setMessage(t(swapped ? "heldRow.swapped" : "heldRow.resumed", { time }));
    setOpen(null);
    bump();
    focusScan();
  }

  /** "will be reviewed by the manager: the discount, the credit over the limit" (an approval given on this device, always reviewed) */
  function reviewNote(flags: ReviewFlag[]): string {
    return flags.length === 0 ? "" : t("review.note", { what: flags.map((f) => t(`review.${f}`)).join(t("review.separator")) });
  }

  /** true = sold; false = it waits for a supervisor's approval of the credit or of a price below the lowest (the approval dialog is open) */
  async function pay(payments: PosPayment[]): Promise<boolean> {
    let invoice: PosInvoice;
    try {
      invoice = await pos.checkout(payments);
    } catch (e) {
      if (e instanceof PosError && e.code === "CREDIT_APPROVAL_REQUIRED") {
        setOpen(null);
        setApproval({ kind: "credit", payments });
        return false;
      }
      if (e instanceof PosError && e.code === "MIN_PRICE_APPROVAL_REQUIRED") {
        const lines = await pos.belowMinimum();
        setOpen(null);
        setApproval({ kind: "minPrice", payments, below: lines });
        return false;
      }
      throw e;
    }
    const buyer = invoice.customer_id ? await db.customers.get(invoice.customer_id) : undefined;
    setLastSale({ invoice, phone: buyer && !buyer.is_cash_customer ? buyer.whatsapp || buyer.phone : null });
    setLastInvoice(invoice);
    setLastSaleAt(Date.now());
    setUndo(null);
    setLineErrors({});
    setCustomerState(null);
    setSelected(null);
    const sold = Number(invoice.change_due) > 0 ? t("soldChange", { number: invoice.number, change: money(invoice.change_due) }) : t("sold", { number: invoice.number });
    const note = reviewNote(pos.lastReviewFlags());
    setMessage(note ? `${sold} — ${note}` : sold);
    terminal.afterSave();
    bump();
    return true;
  }

  /** «سكر» at 90.00, its minimum is 100.00: what the supervisor agrees to */
  function aboutBelow(ls: BelowMin[]): string | null {
    if (ls.length === 0) return null;
    const all = pos.lines();
    return t("approval.below", { lines: ls.map((b) => {
      const line = all.find((l) => l.id === b.lineId);
      return t("approval.belowLine", { name: line ? lineName(line) : b.name_ar, net: money(new Decimal(b.net).toFixed(2)), min: money(b.min) });
    }).join(t("review.separator")) });
  }

  function errorText(e: unknown): string {
    return e instanceof PosError && t.has(`errors.${e.code}`) ? t(`errors.${e.code}`, { name: e.detail ?? "" }) : t("errors.other");
  }

  // a new build is on the server: reload when the till is idle (no line in the sale, no dialog), not while the last sale's change is
  // on screen, and never in a loop (reload-guard); otherwise the banner's «reload now» button
  const idle = lines.length === 0 && !open && !approval && !z;
  useEffect(() => {
    if (!status.updateReady || !idle) return;
    const tryReload = () => {
      if (navigator.onLine && mayAutoReload(window.sessionStorage, Date.now(), lastSaleAt)) {
        markAutoReload(window.sessionStorage, Date.now());
        window.location.reload();
      }
    };
    const wait = lastSaleAt === null ? 0 : Math.max(0, lastSaleAt + AFTER_SALE_MS - Date.now());
    const timer = setTimeout(tryReload, wait);
    return () => clearTimeout(timer);
  }, [status.updateReady, idle, lastSaleAt]);

  const subscriptionOver = info.subscriptionEndsAt ? Date.now() > new Date(info.subscriptionEndsAt).getTime() + GRACE : false;
  // M7: selling cannot happen at all (the subscription is over, or the server stopped this device): the scan field, the cards and «الدفع»
  // are off from the start, with one banner that says why and who lifts it (the device's block is said above the till: PosApp)
  const stopped = subscriptionOver || !!status.blocked;
  const rateStale = info.rateAt ? Date.now() - new Date(info.rateAt).getTime() > DAY : false;
  const cashier = info.users.find((u) => u.member_id === cashierMemberId);
  // the back office's POS review board, for a cashier who resolves the device's documents there (pos.sync.resolve; the page decides)
  const reviewHref = cashier?.permissions.includes("pos.sync.resolve") && info.company ? `/${info.company.id}/sales/pos-review` : null;
  // where the items and the quick buttons are set up (review M4): a link for the owner, who holds every right (the device does not carry
  // the back-office rights inventory.items.manage / terminals.manage of other members); the page checks the right again
  const setupHrefs = cashier?.role === "owner" && info.company
    ? { items: `/${info.company.id}/inventory/items`, quick: `/${info.company.id}/settings/terminals` } : { items: null, quick: null };
  // the company's dashboard (owner request): every member of the company may open it, and the till's cashier is one (the device lists
  // the company's members); in a new tab, so the sale on screen and the till's state stay; online only (the page needs the server)
  const dashboardHref = cashier && info.company && status.online ? `/${info.company.id}` : null;
  // who may approve on this device: another member with the right, pos.use and a POS PIN; those without a POS PIN are named
  const holdersOf = (perm: ServerPermission) => info.users.filter((u) => u.member_id !== cashierMemberId && u.permissions.includes("pos.use") && u.permissions.includes(perm));
  const approvalPerm: ServerPermission = approval?.kind === "credit" ? "sales.credit.override" : "sales.discount.approve";
  const holders = holdersOf(approvalPerm);
  const approvers = holders.filter((u) => u.pos_pin_hash);
  const withoutPin = holders.filter((u) => !u.pos_pin_hash);
  const cartReview = reviewNote(pos.reviewFlags());
  const { waiting, tone } = connectionState(status);
  const connText = !status.online ? t("conn.offline", { count: waiting })
    : waiting > 0 ? t("conn.syncing", { count: waiting }) : t("conn.online");

  // M8: the device's notices that do not stop selling. From a tablet up they are banners above the search; on a phone they fold into
  // «تنبيه (n)» in the bar (a sheet lists them), so the search and the cards stay at the top. A new build is not announced while the till
  // is idle: it reloads by itself then (above).
  // the reload cannot happen by itself now (offline, or it just reloaded: the loop guard): the notice shows even when idle (review M-g)
  const updateHeld = status.updateReady && (!status.online || (typeof window !== "undefined" && !mayAutoReload(window.sessionStorage, Date.now(), null)));
  const notices: { key: string; tone: "warn" | "info"; text: string; action?: ReactNode }[] = [
    ...(rateStale ? [{ key: "rate", tone: "warn" as const, text: t("rateStale") }] : []),
    ...(status.updateReady && (!idle || updateHeld) ? [{ key: "update", tone: "info" as const, text: t("update.ready"),
      action: <Button onClick={() => window.location.reload()}>{t("update.now")}</Button> }] : []),
    ...(status.persisted === false ? [{ key: "storage", tone: "warn" as const, text: t("storageNotPersisted") }] : []),
  ];

  const bar = (
    <ConnectionBar tone={tone} title={`${info.terminal?.name ?? ""} · ${memberLabel(cashier)}`}
      action={<>
        {notices.length > 0 ? (
          <PosNoticeButton><Button variant="ghost" icon="alert" onClick={() => setOpen("notices")}>{t("notices.button", { count: notices.length })}</Button></PosNoticeButton>
        ) : null}
        {dashboardHref ? <PosOutLink href={dashboardHref} icon="home" testId="pos-dashboard" ghost>{t("dashboard.link")}</PosOutLink> : null}
        <Button variant="ghost" onClick={() => setOpen("handover")}>{t("handOver.action")}</Button>
      </>}>
      {connText}
      {status.rejected > 0 ? ` · ${t("conn.rejected", { count: status.rejected })}` : ""}
      {/* the banner above says a block, once; here only what it does not */}
      {status.stopped && !status.blocked && t.has(`openErrors.${status.stopped}`) ? ` · ${t(`openErrors.${status.stopped}`)}` : ""}
      {status.review > 0 ? ` · ${t("conn.review", { count: status.review })}` : ""}
      {status.stopped === "NOT_AUTHENTICATED" && !status.blocked ? <> · <Link href={closedHref(typeof window === "undefined" ? "/" : window.location.pathname)}>{t("signInAgain")}</Link></> : null}
      {status.rejected > 0 || status.review > 0 ? <> · <Button variant="ghost" onClick={() => setOpen("issues")}>{t("conn.details")}</Button></> : null}
      {(status.rejected > 0 || status.review > 0) && reviewHref ? <> · <Link href={reviewHref} newTab>{t("openReview")}</Link></> : null}
    </ConnectionBar>
  );

  const main = (
    <Stack>
      {subscriptionOver ? <Banner tone="error">{t("subscriptionEnded")}</Banner> : null}
      <ParkedMovements terminal={terminal} status={status} />
      {/* O41: a supervisor closed this shift online (or its open was discarded): the till learned it from the server */}
      {status.shiftClosedRemotely ? (
        <Banner tone="info" action={<Button onClick={() => terminal.dismissShiftClosed()}>{t("dismiss")}</Button>}>{t("shiftClosedRemotely")}</Banner>
      ) : null}
      {notices.length > 0 ? (
        <PosNotices>
          {notices.map((n) => <Banner key={n.key} tone={n.tone} action={n.action}>{n.text}</Banner>)}
        </PosNotices>
      ) : null}
      {status.stuck ? (
        <Banner tone="warn" action={<>
          <Button onClick={() => void terminal.retry()}>{t("stuck.retry")}</Button>
          {/* the shift the server holds is resolved on the review board: open it for a cashier who may (C9, nav N3) */}
          {status.stuck.code === "SHIFT_HELD" && reviewHref ? <Link href={reviewHref} newTab>{t("openReview")}</Link> : null}
        </>}>
          {`${status.stuck.number ? t("stuck.which", { number: status.stuck.number }) : ""}${t(`stuck.${status.stuck.code}`)}`}
        </Banner>
      ) : null}
      <PosSellArea disabled={stopped}>
        <PosBrowser
          setup={setupHrefs}
          search={(
            <>
              {/* the scanner types here and presses Enter (scan); typing filters the cards below as you go */}
              <TextInput ref={scanRef} label={t("scan")} autoComplete="off" onKeyDown={onScanKey} disabled={!shift || stopped} enterKeyHint="enter" type="search"
                onChange={(e) => onSearchInput(e.currentTarget.value)}
                onBlur={() => {
                  // only when the focus went nowhere (a click on the page's background): never away from a card, a quantity, the undo
                  setTimeout(() => {
                    const a = document.activeElement;
                    if ((a === null || a === document.body) && shift && !open && !approval && !z) focusScan();
                  }, 0);
                }} />
              <PosStatusLine warn={status_.warn}>{status_.text}</PosStatusLine>
            </>
          )}
          data={catalog}
          index={index}
          quick={info.quick}
          prices={prices}
          lines={lines}
          query={query}
          filter={filter}
          onFilter={(f) => { setFilter(f); }}
          onAdd={(card, via) => void onCard(card, via)}
          onUnits={(item) => { setUnitsItem(item); setOpen("units"); }}
          grid={gridRef}
          thumbs={terminal.thumbs}
        />
      </PosSellArea>
    </Stack>
  );

  /**
   * «الدفع» (the button, F12, the phone bar). Stops first, with the reason and the focus where it is fixed, on a line still waiting for its
   * weight (review M2) or for its typed price (H2); the sale itself refuses both too (WEIGHT_REQUIRED, PRICE_REQUIRED). Then the dialog
   * opens over what checkout will settle against (paymentContext).
   */
  async function openPay() {
    if (stopped) return;
    const ls = pos.lines();
    const weight = ls.find((l) => l.needs_weight);
    if (weight) {
      refuse(t("errors.WEIGHT_REQUIRED"));
      setSelected(weight.id);
      document.getElementById(`pos-qty-${weight.id}`)?.focus();
      return;
    }
    const price = ls.find((l) => l.needs_price);
    if (price) {
      refuse(t("errors.PRICE_REQUIRED", { name: lineName(price) }));
      setSelected(price.id);
      document.getElementById(`pos-price-${price.id}`)?.focus();
      return;
    }
    const ctx = await pos.paymentContext();
    if (!ctx) return refuse(t("errors.DISCOUNT_EXCEEDS"));
    setPayCtx(ctx);
    setOpen("pay");
  }

  /** «خصم» (M2): on the whole invoice (F4, the button) or on one line (its own button); with the cashier's limit under the field */
  async function openDiscount(lineId: string | null) {
    setDiscountFor(lineId);
    setDiscountLimit(await pos.discountLimit());
    setOpen("discount");
  }

  /** the customer of the sale: the lines at a list price are priced again from that customer's list (setCustomer) */
  async function chooseCustomer(c: LocalCustomer | null) {
    await pos.setCustomer(c ? c.id : null);
    setUndo(null); // a removed line's price belonged to the other customer's list
    setCustomerState(c && !c.is_cash_customer ? c : null);
    bump();
  }

  /** the held carts' rows (M3): «14:32 · 3 أصناف · 12,500.00 · أحمد» */
  const [heldRows, setHeldRows] = useState<{ id: string; time: string; text: string }[]>([]);
  useEffect(() => {
    let live = true;
    void Promise.all(held.map(async (h) => {
      const s = heldSummary(h.cart);
      const c = s.customerId ? await db.customers.get(s.customerId) : undefined;
      const time = heldTime(h.saved_at);
      // review M-k: a held cart with a line still waiting for its price says so (it cannot be paid as it is)
      const text = [time, t("heldRow.lines", { count: s.lines }), s.total === null ? null : money(s.total), c && !c.is_cash_customer ? c.name : null,
        s.unpriced > 0 ? t("heldRow.unpriced") : null]
        .filter(Boolean).join(" · ");
      return { id: h.id, time, text };
    })).then((rows) => { if (live) setHeldRows(rows); });
    return () => { live = false; };
  }, [held, db, t]);

  function commitQty(l: CartLine, raw: string) {
    const v = normalizeDigits(raw.trim());
    // a line waiting for its weight (review M2): any weight typed counts, even the 1 it holds meanwhile; an empty field is no answer yet
    if (l.needs_weight ? !v : v === fmtQty(l.qty) || v === l.qty) return;
    try {
      pos.setQty(l.id, v);
      dropError(l.id);
      setMessage("");
    } catch (e) {
      setLineErrors((x) => ({ ...x, [l.id]: errorText(e) }));
      setMessage(errorText(e));
    }
    bump();
  }

  async function commitPrice(l: CartLine, raw: string) {
    const v = normalizeDigits(raw.trim());
    if (!v) return;
    try {
      await pos.setPrice(l.id, v);
      dropError(l.id);
      setMessage(reviewNote(pos.reviewFlags()));
    } catch (e) {
      setLineErrors((x) => ({ ...x, [l.id]: errorText(e) }));
      setMessage(errorText(e));
    }
    bump();
  }

  const minOf = new Map(below.lines.map((b) => [b.lineId, b.min]));
  const lineViews: PosLineView[] = lines.map((l, i) => {
    const name = lineName(l);
    const min = minOf.get(l.id);
    return {
      id: l.id,
      name,
      detail: `${l.needs_price ? "—" : money(l.unit_price)} × ${fmtQty(l.qty)}`,
      total: totals ? money(totals.rows[i].lineTotal) : "",
      discount: l.discount_pct ? t("lines.discountPct", { pct: fmtQty(l.discount_pct) }) : null,
      qty: fmtQty(l.qty),
      decimal: l.fraction.weighedBase || l.fraction.unitAllows !== false,
      labels: { qty: t("lines.qtyOf", { name }), minus: t("lines.minusOf", { name }), plus: t("lines.plusOf", { name }), remove: t("lines.remove", { name }) },
      needsPrice: l.needs_price ? { label: t("lines.priceOf", { name }) } : null,
      needsWeight: l.needs_weight ? { hint: t("lines.weightOf", { name }) } : null,
      error: lineErrors[l.id] ?? null,
      warn: min ? t(below.own ? "lines.belowMinOwn" : "lines.belowMin", { min: money(min) }) : null,
      discountAction: { label: t("actions.lineDiscount", { name }) },
    };
  });
  // the pieces in the cart: a weighed line counts as one
  const pieces = lines.reduce((a, l) => a.plus(l.is_weighed ? 1 : l.qty), new Decimal(0)).toNumber();
  // none for an empty cart (no «0 صنف · 0 قطعة»)
  const countText = lines.length > 0 ? t("cart.count", { lines: lines.length, items: pieces }) : undefined;
  const byLineId = new Map(lines.map((l) => [l.id, l]));

  /** the phone bar's «الفاتورة»: scrolls to the cart and puts the focus there (no #fragment: no history entry for the back button) */
  function showCart() {
    const el = document.getElementById("pos-cart");
    if (!el) return;
    const reduce = window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;
    el.scrollIntoView({ block: "start", behavior: reduce ? "auto" : "smooth" });
    el.focus({ preventScroll: true });
  }

  /** the phone bar's held badge: scrolls to the held invoices */
  function showHeld() {
    const el = document.getElementById("pos-held");
    if (!el) return;
    const reduce = window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;
    el.scrollIntoView({ block: "start", behavior: reduce ? "auto" : "smooth" });
  }

  const priceMissing = lines.some((l) => l.needs_price);
  // L1: the breakdown only where it says something the total does not (a discount, a tax; a subtotal that differs from the total)
  const breakdown = totals ? [
    ...(totals.subtotal !== totals.total ? [{ term: t("receipt.subtotal"), value: money(totals.subtotal) }] : []),
    ...(Number(totals.discountTotal) > 0 ? [{ term: t("receipt.discount"), value: money(totals.discountTotal) }] : []),
    ...(Number(totals.taxTotal) > 0 ? [{ term: t("receipt.tax"), value: money(totals.taxTotal) }] : []),
  ] : [];
  const sold = lines.length === 0 ? lastSale : null;
  const shareText = sold ? t("lastSale.message", {
    number: sold.invoice.number, company: info.company?.name ?? "", total: money(sold.invoice.totals.total),
    url: typeof window === "undefined" ? "" : `${window.location.origin}/share/${sold.invoice.share_token}`,
  }) : "";

  const side = (
    <>
      <PosCartHead title={t("cart.title")} count={countText}
        action={lines.length > 0 ? <Button variant="ghost" icon="trash" onClick={() => setOpen("clear")}>{t("cart.clear")}</Button> : null} />
      <PosCartLines
        label={t("lines.label")}
        lines={lineViews}
        selectedId={selected}
        flashId={flash}
        empty={sold ? t("lastSale.next") : t("lines.empty")}
        onSelect={(id) => setSelected(id)}
        onStep={(id, delta, via) => { const l = byLineId.get(id); if (l) step(l, delta, via); }}
        onQty={(id, raw, viaEnter) => { const l = byLineId.get(id); if (l) commitQty(l, raw); if (viaEnter) focusScan(); }}
        onPrice={(id, raw) => { const l = byLineId.get(id); if (l) void commitPrice(l, raw); }}
        onRemove={(id, via) => { const l = byLineId.get(id); if (l) removeLine(l, via); }}
        onDiscount={(id) => void openDiscount(id)}
      />
      {undo ? (
        <PosUndo key={undo.removed.line.id} text={t("cart.removed", { name: undo.name })} actionLabel={t("cart.undo")} onAction={() => void restore()}
          focus={undo.focus} ms={UNDO_MS} onExpire={() => setUndo(null)} onFocusGone={() => focusScan()} />
      ) : null}
      {heldRows.length > 0 ? (
        <PosPanel>
          <Heading id="pos-held">{t("heldCarts")}</Heading>
          <List>
            {heldRows.map((h) => (
              <ListItem key={h.id}>
                <Button variant="ghost" icon="clock" onClick={() => void resume(h.id)} aria-label={t("heldRow.resume", { detail: h.text })}>
                  {h.text}
                </Button>
              </ListItem>
            ))}
          </List>
        </PosPanel>
      ) : null}
      <PosPanel>
        <Heading>{t("drawer")}</Heading>
        <Row>
          <Button icon="plus" disabled={!shift} onClick={() => { setCashKind("in"); setOpen("cash"); }}>{t("actions.cashIn")}</Button>
          <Button icon="minus" disabled={!shift} onClick={() => { setCashKind("out"); setOpen("cash"); }}>{t("actions.cashOut")}</Button>
        </Row>
        {lastInvoice && !sold ? (
          <Button variant="ghost" icon="print" onClick={() => void printInvoice(lastInvoice)}>{t("lastSale.reprintLast", { number: lastInvoice.number })}</Button>
        ) : null}
        <Text variant="meta">{t("drawerCloseHint")}</Text>
      </PosPanel>
      {/* pos-compact-cart: the amount due, the actions and «الدفع» last, pinned to the pane's foot from a tablet up; the rest scrolls */}
      <PosCartFoot>
        {sold ? (
          // H3: the sale just made, until the next item: the change to give back is the large figure
          <LastSaleDisplay testId="pos-last-sale"
            label={Number(sold.invoice.change_due) > 0 ? t("lastSale.change") : t("lastSale.done")}
            figure={Number(sold.invoice.change_due) > 0 ? `${money(sold.invoice.change_due)} ${t("currency")}` : null}
            number={t("lastSale.number", { number: sold.invoice.number })}
            actions={<>
              <Button icon="print" onClick={() => void printInvoice(sold.invoice)}>{t("lastSale.reprint")}</Button>
              <PosOutLink href={whatsappHref(sold.phone, shareText)} icon="message" testId="pos-whatsapp">{t("lastSale.whatsapp")}</PosOutLink>
            </>} />
        ) : null}
        {breakdown.length > 0 && !sold ? <DescriptionList items={breakdown} /> : null}
        {cartReview ? <Text variant="meta">{cartReview}</Text> : null}
        <Row>
          <Button disabled={lines.length === 0} onClick={() => void openDiscount(null)} aria-keyshortcuts="F4">{t("actions.discount")}<KeyHint k="F4" /></Button>
          <Button disabled={!shift} onClick={() => setOpen("customer")} aria-keyshortcuts="F2">{t("actions.customer")}<KeyHint k="F2" /></Button>
          <Button disabled={lines.length === 0} onClick={() => void hold()} aria-keyshortcuts="F8">{t("actions.hold")}<KeyHint k="F8" /></Button>
        </Row>
        <PosPayBar>
          <Button variant="primary" disabled={lines.length === 0 || !shift || stopped} onClick={() => void openPay()} aria-keyshortcuts="F12">
            {t("actions.pay")}<KeyHint k="F12" />
          </Button>
          {sold ? null : (
            <TotalDisplay label={t("total")} value={totals ? money(totals.total) : "0.00"} testId="pos-total"
              sub={customer ? t("customerIs", { name: customer.name }) : t("cashCustomer")}
              note={priceMissing ? t("cart.priceMissing") : null} />
          )}
        </PosPayBar>
      </PosCartFoot>
    </>
  );

  const discountLine = discountFor ? lines.find((l) => l.id === discountFor) ?? null : null;

  return (
    <>
      <PosShell label={t("title")} bar={bar} main={main} side={side} sideId="pos-cart" sideLabel={t("cart.label")}
        bottom={(
          <PosMobileBar totalLabel={t("total")} total={totals ? money(totals.total) : "0.00"} count={countText}
            cartLabel={t("mobile.cart")} onCart={showCart} payLabel={t("mobile.pay")} payDisabled={lines.length === 0 || !shift || stopped}
            onPay={() => void openPay()} held={held.length > 0 ? { label: t("mobile.held", { count: held.length }), onClick: showHeld } : null} />
        )} />
      <OpenShiftDialog open={shift === null && !z && !handingOver} lastClose={lastClose}
        onHandOver={() => { setHandingOver(true); setOpen("handover"); }} onOpen={async (cash) => {
          try {
            const doc = await pos.openShift(cash);
            setShift({ ...doc, status: "open" });
            terminal.dismissShiftClosed();
          } catch (e) {
            // the device took over the server's open shift meanwhile (its storage had been lost): continue that one
            if (e instanceof PosError && e.code === "SHIFT_OPEN") return setShift((await pos.currentShift()) ?? null);
            throw e;
          }
          terminal.afterSave();
          terminal.shiftOpened();
        }} errorText={errorText} />
      {open === "pay" ? (
        <PayDialog open={open === "pay"} ctx={payCtx} customer={customer} db={db} focusAmount={lastPointer.current !== "touch"}
          onPickCustomer={async (c) => { await chooseCustomer(c); setPayCtx(await pos.paymentContext()); }}
          onClose={() => { setOpen(null); focusScan(); }}
          onPay={async (p) => { if (await pay(p)) { setOpen(null); focusScan(); } }} errorText={errorText}
          codeError={(code) => (t.has(`errors.${code}`) ? t(`errors.${code}`, { name: "" }) : t("errors.other"))} />
      ) : null}
      {open === "discount" ? (
        <DiscountDialog open={open === "discount"} lineName={discountLine ? lineName(discountLine) : null} limit={discountLimit}
          onClose={() => { setOpen(null); focusScan(); }}
          onApply={async (pct) => {
            const lineId = discountLine ? discountLine.id : null;
            const r = await pos.applyDiscount(lineId, pct);
            if (r.ok) { setOpen(null); setMessage(r.review ? reviewNote(pos.reviewFlags()) : ""); bump(); focusScan(); return null; }
            if (r.reason === "APPROVAL_REQUIRED") {
              // nobody on this device can approve it: said here, with the fix, instead of an approval dialog with no one to choose (M2)
              if (holdersOf("sales.discount.approve").every((u) => !u.pos_pin_hash)) return t("discountErrors.NO_APPROVER");
              setOpen(null);
              setApproval({ kind: "discount", lineId, pct, below: r.below ?? [] });
              return null;
            }
            return t(`discountErrors.${r.reason}`);
          }} />
      ) : null}
      {approval !== null ? (
        <ApproveDiscount key={approval.kind} open={approval !== null} kind={approval.kind} about={approval.kind === "credit" ? null : aboutBelow(approval.below)} approvers={approvers} withoutPin={withoutPin} db={db}
          onClose={() => { setApproval(null); focusScan(); }}
          onApproved={async (approverMemberId) => {
            if (!approval) return t("errors.other");
            if (approval.kind === "credit") {
              const c = await pos.approveCredit(approverMemberId);
              if (!c.ok) return c.reason === "APPROVAL_REQUIRED" ? t("approval.notAllowed") : t(`discountErrors.${c.reason}`);
              try {
                await pay(approval.payments);
              } catch (e) {
                return errorText(e);
              }
              setApproval(null);
              focusScan();
              return null;
            }
            if (approval.kind === "minPrice") {
              const m = await pos.approveMinPrice(approverMemberId);
              if (!m.ok) return m.reason === "APPROVAL_REQUIRED" ? t("approval.notAllowed") : t(`discountErrors.${m.reason}`);
              try {
                if (!(await pay(approval.payments))) return null; // the credit over the limit is asked for next, in the same dialog
              } catch (e) {
                return errorText(e);
              }
              setApproval(null);
              focusScan();
              return null;
            }
            const r = await pos.applyDiscount(approval.lineId, approval.pct, { approverMemberId });
            if (!r.ok) return r.reason === "APPROVAL_REQUIRED" ? t("approval.notAllowed") : t(`discountErrors.${r.reason}`);
            setApproval(null);
            setMessage(reviewNote(pos.reviewFlags()));
            bump();
            focusScan();
            return null;
          }} />
      ) : null}
      {open === "customer" ? (
        <CustomerDialog open={open === "customer"} db={db} onClose={() => { setOpen(null); focusScan(); }}
          onPick={async (c) => {
            await chooseCustomer(c);
            setOpen(null);
            focusScan();
          }} />
      ) : null}
      {open === "cash" ? (
        <CashDialog open={open === "cash"} kind={cashKind} counters={info.counters} onClose={() => { setOpen(null); focusScan(); }} errorText={errorText}
          onRefresh={() => void terminal.refresh()}
          onSave={async (kind, amount, counter, reason) => { await pos.cashMovement(kind, amount, counter, reason); terminal.afterSave(); setOpen(null); setMessage(t("cashSaved")); focusScan(); }} />
      ) : null}
      {open === "close" ? (
        <CloseShiftDialog open={open === "close"} onClose={() => { setOpen(handingOver ? "handover" : null); focusScan(); }} errorText={errorText}
          onCloseShift={async (counted) => {
            const current = shift;
            await pos.closeShift(counted);
            terminal.afterSave();
            setOpen(null);
            if (current) setZ(await zReport(db, current.client_uuid));
            setShift(null);
          }} />
      ) : null}
      <ZDialog report={z} logo={() => cachedLogo(db)} onClose={() => {
        setZ(null);
        if (handingOver) setOpen("handover");
      }} />
      {open === "handover" ? (
        <HandOverDialog online={status.online} shiftOpen={!!shift} unsent={status.unsent} syncing={status.syncing} reviewHref={reviewHref}
          held={!!status.held} stuck={status.stuck?.code ?? null} heldCarts={status.heldCarts}
          shiftsHref={info.company ? `/${info.company.id}/sales/pos-shifts` : null}
          onCloseShift={() => { setHandingOver(true); setOpen("close"); }}
          onUpload={() => terminal.retry()}
          onRecheck={() => terminal.refresh()}
          onSignOut={onSignOut}
          onClose={() => { setHandingOver(false); setOpen(null); focusScan(); }} />
      ) : null}
      <SyncIssuesDialog open={open === "issues"} db={db} onClose={() => { setOpen(null); focusScan(); }} />
      {open === "notices" ? (
        <Dialog open onClose={() => { setOpen(null); focusScan(); }} title={t("notices.title")} closeLabel={t("z.done")}>
          <Stack>{notices.map((n) => <Banner key={n.key} tone={n.tone} action={n.action}>{n.text}</Banner>)}</Stack>
        </Dialog>
      ) : null}
      {open === "units" && unitsItem ? (
        <UnitsDialog open name={displayName(unitsItem, locale)}
          units={unitsItem.units.map((u) => {
            // a unit whose name is not on the device (review M5): "base unit" for the base, else the unit's id; never the item's code
            const base = u.unit_id === unitsItem.base_unit_id;
            const named = unitName(catalog.units, u.unit_id, locale);
            return { id: u.id, label: named || (base ? t("units.base") : u.unit_id), base: base && !!named,
              price: prices[u.id] === undefined || prices[u.id] === null ? null : money(prices[u.id]!) };
          })}
          onClose={() => { setOpen(null); setUnitsItem(null); focusScan(); }}
          onPick={async (unitId) => { const item = unitsItem; setOpen(null); setUnitsItem(null); await pick(item, unitId); focusScan(); }} />
      ) : null}
      <ConfirmDialog open={open === "clear"} tone="danger" title={t("cart.clearTitle")} confirmLabel={t("cart.clearConfirm")} cancelLabel={t("cancel")}
        onClose={() => { setOpen(null); focusScan(); }}
        onConfirm={async () => {
          await pos.clear();
          setCustomerState(null);
          setSelected(null);
          setUndo(null);
          setLineErrors({});
          setOpen(null);
          setMessage(t("cart.cleared"));
          bump();
          focusScan();
        }}>
        <Text>{t("cart.clearBody", { count: countText ?? "" })}</Text>
      </ConfirmDialog>
    </>
  );
}

/** a held cart's time, as the row and the message after a resume say it */
function heldTime(at: string | undefined): string {
  return at ? new Date(at).toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" }) : "";
}
