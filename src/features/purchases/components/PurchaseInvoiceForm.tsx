"use client";

import { draftOf, nextVersion } from "@/lib/actions/recorded-read";
import { useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { useNegativeCash } from "@/components/NegativeCash";
import { Alert, ErrorAlert, FieldError } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { stopAtUnreadDate } from "@/components/ui/unread-date";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { CellInput, RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { Actions, Row, Stack } from "@/components/ui/layout";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useStartOver } from "@/lib/hooks/useStartOver";
import { usePlace } from "@/lib/hooks/usePlace";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { ActionResult } from "@/lib/actions/result";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { parseUnits } from "@/lib/money/decimal-text";
import { startUnit } from "@/lib/inventory/start-unit";
import type { LookupItem } from "@/types/inventory";
import type { OrderDetail, PriceSuggestion, PurchaseInvoiceDetail, SupplierRow } from "@/types/purchases";
import type { CashBoxRef, SaleTax, WarehouseRef } from "@/types/sales";
import { confirmPurchaseAction, itemFlagsAction, orderLinesAction, savePurchaseDraftAction } from "../actions";
import { AUTO_DUE, allocateByValue, badNumber, centsText, dueDateFromDraft, dueDateMode, dueDatePayload, dueDateProblem, dueFrom, editDueDate, fractionToPercent, lineAmounts, lineWarehouse, percentToFraction, shownDueDate, sumLines, supplierDateProblem, toBase, typed } from "../purchase-model";
import type { DueDateState } from "../purchase-model";
import { NO_PURCHASE_ERRORS, purchaseErrorsOf, purchaseWarning, recordFix } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { useItemSearch } from "./use-item-search";
import { money } from "./format";
import { carryBranch, hrefWithBranch } from "@/lib/branch/current-branch";
import { receiveHref } from "@/lib/inventory/receipt-links";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";

// fetched when first needed (the 200 KB budget of this route): the price suggestions after a post, the supplier dialog when opened
const PriceSuggestions = lazyRetry(() => import("./PriceSuggestions").then((m) => m.PriceSuggestions));
// the accountant's parts (the supplier's number and date, the rate, the extra costs): not in the merchant's quick form (M-10)
const InvoiceHeaderFields = lazyRetry(() => import("./InvoiceFullParts").then((m) => m.InvoiceHeaderFields));
const ReceiptModeFields = lazyRetry(() => import("./InvoiceFullParts").then((m) => m.ReceiptModeFields));
const ExtrasCard = lazyRetry(() => import("./InvoiceFullParts").then((m) => m.ExtrasCard));
const SupplierCreditNotice = lazyRetry(() => import("./SupplierCreditNotice").then((m) => m.SupplierCreditNotice));
const SupplierQuickAdd = lazyRetry(() => import("./SupplierQuickAdd").then((m) => m.SupplierQuickAdd));

type Unit = { unitId: string; name: string; factor: string };
type Line = {
  key: string; itemId: string; itemCode: string; itemName: string; units: Unit[]; unitId: string; qty: string; unitCost: string;
  discount: string; taxId: string; batchNo: string; expiryDate: string; trackBatches: boolean | null; orderLineId?: string;
  /** T013: the warehouse the person chose for it (read through ownOf); absent = the invoice's, and it follows it */
  warehouseId?: string;
};
export type Extra = { key: string; description: string; amount: string; paidBy: "cash" | "supplier"; cashAccountId: string };
type PayMode = "credit" | "paid" | "part";
type Posted = { id: string; number: string; suggestions: PriceSuggestion[]; replayed: boolean; /** T013: nothing of it is in stock yet */ later: boolean };

let seq = 0;
const nextKey = () => `l${++seq}`;
const SHOWN = ["supplier_id", "warehouse_id", "supplier_invoice_no", "supplier_invoice_date", "invoice_date", "due_date", "exchange_rate", "order_id", "receipt_mode", "expected_arrival_date"] as const;

/**
 * A purchase invoice (PRD 05 §4). `quick` is «اشتريت بضاعة» for the merchant on a phone: supplier, items by barcode, quantity, price and
 * «دفعت / آجل». `full` adds what the accountant needs: the supplier's invoice number and date, the rate (a USD supplier), a link to an
 * order, the line discount (typed as a PERCENT, stored as a fraction: carry 4), the tax, the batches, extra costs (transport, clearance:
 * SDG, allocated by line value, q2) and a draft. «رحّل» saves and posts as ONE idempotent step (Review Focus 2: two presses, one invoice);
 * after it the new costs and the sale price suggestions are shown, editable for a holder of inventory.prices.manage (hidden otherwise).
 */
function PurchaseInvoiceFormBody({ companyId, mode, suppliers: initialSuppliers, warehouses, defaultWarehouseId, place, boxes, taxes, usdRate, today, can, draft, order, openOrders = [], initialSupplierId, back, onAnother }: {
  companyId: string; mode: "quick" | "full"; suppliers: SupplierRow[]; warehouses: WarehouseRef[]; boxes: CashBoxRef[]; taxes: SaleTax[];
  /** R42: where a NEW invoice is received (the shell's branch, else the main one); a draft or an order keeps its own */
  defaultWarehouseId: string;
  /** the document's branch (R42) and the branches' names: the form starts on that branch's own, or on none and says so */
  place: DocumentPlace;
  /** today's USD rate (a back-dated invoice is posted at the rate of its date, Review Focus 1) */
  usdRate: string | null; today: string;
  can: { manageSuppliers: boolean; prices: boolean; itemsManage: boolean; rateOverride: boolean; openInvoice: boolean; /** T013: may receive goods */ receive?: boolean; /** may read what we owe a supplier (T009: his credit limit's notice) */ debts?: boolean };
  /** a saved draft to continue */
  draft?: PurchaseInvoiceDetail | null;
  /** an order this invoice receives (opened from the order's «سجّل فاتورة المورد») */
  order?: OrderDetail | null;
  /** the open orders the full form may receive */
  openOrders?: { id: string; number: string; supplierId: string }[];
  initialSupplierId?: string; back?: string | null;
  /** «فاتورة أخرى» after a post */
  onAnother: () => void;
}) {
  const created = useFormCreated();
  const cash = useNegativeCash();
  const t = useTranslations("purchases.invoice");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const tr = useTranslations("purchases.receipt");
  const ts = useTranslations("purchases.suppliers");
  const ui = useUiMessages();
  const at = usePlace(place);
  const router = useRouter();
  const notify = useNotify();
  /**
   * ONE request id for this invoice and one for its post, whatever is edited: after a lost answer the server finds what the earlier press
   * saved, and the press ends in one invoice with what is on the screen, or in a refusal that names the invoice recorded. An id per
   * content recorded a changed invoice twice (stock, the supplier's debt and the order's received quantity).
   */
  const doc = useDocumentRequestId();
  const postId = useRef<string | null>(null);
  const settled = () => { doc.reset(); postId.current = null; };
  const busy = useRef(false);
  const full = mode === "full";

  const [suppliers, setSuppliers] = useState(initialSuppliers);
  const [supplierId, setSupplierId] = useState(draft?.supplierId ?? order?.supplierId ?? (suppliers.some((s) => s.id === initialSupplierId) ? initialSupplierId! : ""));
  const supplier = suppliers.find((s) => s.id === supplierId) ?? null;
  const currency = supplier?.currency ?? draft?.currency ?? "SDG";
  // null = not chosen yet: it follows the default (Next keeps this page alive, so the shell's branch can change under an empty form); the
  // first item, an extra cost or a payment box or amount settles it like a choice by hand (those boxes are of its branch)
  const [pickedWarehouse, setWarehouseId] = useState<string | null>(draft?.warehouseId ?? order?.warehouseId ?? null);
  const wanted = pickedWarehouse ?? defaultWarehouseId;
  // a draft or order whose warehouse was stopped since: an empty field to choose in, not the first option shown while the old id is sent
  const warehouseId = warehouses.some((w) => w.id === wanted) ? wanted : "";
  const branchId = warehouses.find((w) => w.id === warehouseId)?.branchId ?? null;
  const [invoiceNo, setInvoiceNo] = useState(draft?.supplierInvoiceNo ?? "");
  const [invoiceDate, setInvoiceDate] = useState(draft?.invoiceDate ?? "");
  /** T009: the date on the supplier's own invoice: the due date alone is counted from it */
  const [supplierDate, setSupplierDate] = useState(draft?.supplierInvoiceDate ?? "");
  // M2: the due date: a day the person chose, else automatic (the date + the supplier's terms; the post resolves and stores it)
  const [due, setDue] = useState<DueDateState>(() => dueDateFromDraft(draft?.dueDate));
  const termsDays = supplier?.paymentTermsDays ?? null;
  const [rate, setRate] = useState(draft?.exchangeRate !== null && draft?.exchangeRate !== undefined ? String(draft.exchangeRate) : "");
  const [orderId, setOrderId] = useState(draft?.orderId ?? order?.id ?? "");
  const [notes, setNotes] = useState(draft?.notes ?? "");
  /** T013: its goods are received later, by receipt notes (the full form alone asks: the quick one records what is in hand) */
  const [later, setLater] = useState(draft?.receiptMode === "later");
  const [arrival, setArrival] = useState(draft?.expectedArrivalDate ?? "");
  const [lines, setLines] = useState<Line[]>(() => initialLines(draft, order));
  const [extras, setExtras] = useState<Extra[]>(() => (draft?.extraCosts ?? []).map((x) => ({ key: nextKey(), description: x.description ?? "", amount: String(x.amount), paidBy: x.paidBy, cashAccountId: x.cashAccountId ?? "" })));
  const draftPaid = draft?.draftPayments ?? [];
  const [payMode, setPayMode] = useState<PayMode>(draftPaid.length > 0 ? "part" : mode === "quick" ? "paid" : "credit");
  // null = not chosen yet: the first box that fits; settled when the amount is typed and at sending, as in the other money forms
  const [payBox, setPayBox] = useState<string | null>(draftPaid[0]?.cash_account_id ?? null);
  const [payAmount, setPayAmount] = useState(draftPaid[0] ? String(draftPaid[0].amount) : "");
  const [reference, setReference] = useState(draftPaid[0]?.reference ?? "");
  const [errors, setErrors] = useErrorState<PurchaseErrors>(NO_PURCHASE_ERRORS);
  const [pending, setPending] = useState<"post" | "draft" | null>(null);
  const [posted, setPosted] = useState<Posted | null>(null);
  const [draftId, setDraftId] = useState(draft?.id ?? "");
  /** the version of that draft this form holds: a colleague's change after it is refused and said */
  const version = useRef<string | undefined>(draft?.updatedAt);
  const [quickAdd, setQuickAdd] = useState(false);
  const addOnce = useCreateOnce();
  /** the supplier an earlier press of the quick add had recorded */
  const [lost, setLost] = useErrorState(false);

  /** where a line may go: the warehouses of the invoice's branch */
  const places = warehouses.filter((w) => w.branchId === branchId);
  const ownOf = (l: Line) => lineWarehouse(l, warehouses, branchId);
  // T013: also when one is left and a line still names another (stopped since): that line asks for a choice
  const several = full && (places.length > 1 || lines.some((l) => ownOf(l) && !places.some((w) => w.id === ownOf(l))));
  /** lines whose chosen warehouse is of the branch the invoice left: they go into the invoice's, and the form says so */
  const unplaced = lines.filter((l) => l.warehouseId && !ownOf(l));
  const usableBoxes = boxes.filter((b) => b.branchId === branchId && b.currency === currency);
  const sdgBoxes = boxes.filter((b) => b.branchId === branchId && b.currency === "SDG");
  const box = (payBox === null ? usableBoxes[0] : usableBoxes.find((b) => b.id === payBox)) ?? null;
  const settlePayBox = () => setPayBox((p) => p ?? box?.id ?? null);
  /** Another warehouse or supplier: a payment box that no longer fits goes; under a typed amount no other takes its place (the person chooses). */
  function refit(nextBranch: string | null, nextCurrency: string) {
    if (payBox !== null && !boxes.some((b) => b.id === payBox && b.branchId === nextBranch && b.currency === nextCurrency)) setPayBox(payMode === "part" && payAmount.trim() !== "" ? "" : null);
    // an extra cost's box is of the old branch: back to «default» (the select showed that already while the old id was sent)
    if (nextBranch !== branchId) setExtras((xs) => xs.map((x) => ({ ...x, cashAccountId: "" })));
  }
  function chooseWarehouse(id: string) {
    refit(warehouses.find((w) => w.id === id)?.branchId ?? null, currency);
    setWarehouseId(id);
  }
  function chooseSupplier(id: string, list = suppliers) {
    refit(branchId, list.find((s) => s.id === id)?.currency ?? "SDG");
    setSupplierId(id);
  }
  const taxOf = (id: string) => taxes.find((x) => x.id === id) ?? null;
  const amountsOf = (l: Line) => {
    const tax = l.taxId ? taxOf(l.taxId) : null;
    return lineAmounts(l.qty || "0", l.unitCost || "0", percentToFraction(l.discount) ?? "0", tax ? { rate: tax.rate, inclusive: tax.inclusive } : null);
  };
  const totals = sumLines(lines.map(amountsOf));
  const effectiveRate = currency === "USD" ? (typed(rate) || usdRate || "") : "1";
  // every typed number is read once through typed() (Arabic digits, separators: fix round 1, I-2)
  const extraCents = extras.reduce((a, x) => a + (/^\d+(\.\d{1,2})?$/.test(typed(x.amount)) ? parseUnits(typed(x.amount), 2) ?? BigInt(0) : BigInt(0)), BigInt(0));
  const shares = allocateByValue(lines.map((l) => toBase(amountsOf(l)?.net ?? BigInt(0), effectiveRate || "0") ?? BigInt(0)), extraCents);

  function edited() { setErrors(NO_PURCHASE_ERRORS); }
  const patch = (key: string, p: Partial<Line>) => { edited(); setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...p } : l))); };

  // ------------------------------------------------------------------ items: search, barcode (Enter), the batch flag
  async function add(item: LookupItem) {
    edited();
    setWarehouseId(warehouseId);
    const unit = startUnit(item, "purchase");
    // a line that goes into another warehouse is left as it is: the same item for the invoice's is another line (T013)
    const same = lines.find((l) => l.itemId === item.id && l.unitId === unit?.unitId && !l.orderLineId && (ownOf(l) ?? warehouseId) === warehouseId);
    if (same) { patch(same.key, { qty: String(Number(typed(same.qty) || "0") + 1) }); return; }
    const key = nextKey();
    setLines((ls) => [...ls, {
      key, itemId: item.id, itemCode: item.code, itemName: item.nameAr, units: item.units.map((u) => ({ unitId: u.unitId, name: u.nameAr, factor: u.factor })),
      unitId: unit?.unitId ?? "", qty: "1", unitCost: "", discount: "", taxId: "", batchNo: "", expiryDate: "", trackBatches: null,
    }]);
    const flags = await itemFlagsAction({ companyId, itemIds: [item.id] }).catch(() => null);
    const tracked = flags?.ok ? flags.data.find((f) => f.id === item.id)?.trackBatches ?? false : false;
    setLines((ls) => ls.map((l) => (l.key === key ? { ...l, trackBatches: tracked } : l)));
  }
  const finder = useItemSearch(companyId, branchId, (it) => void add(it), { notFound: (code) => t("notFound", { code }), failed: t("lookupFailed") }, "purchase");

  async function chooseOrder(id: string) {
    setOrderId(id);
    edited();
    if (!id) return;
    const res = await orderLinesAction({ companyId, orderId: id }).catch(() => null);
    if (!res?.ok) { setErrors({ ...NO_PURCHASE_ERRORS, form: t("orderLoadFailed") }); return; }
    setLines(orderLines(res.data));
    chooseWarehouse(res.data.warehouseId);
  }

  // ------------------------------------------------------------------ the payload
  function payments() {
    if (payMode === "credit" || !box) return [];
    const amount = payMode === "paid" ? centsText(totals.total) : typed(payAmount);
    return [{ method: box.kind === "bank" ? "bank" as const : "cash" as const, amount, cashAccountId: box.id, ...(reference.trim() ? { reference: reference.trim() } : {}) }];
  }
  function invoiceBody() {
    return {
      ...(draftId ? { id: draftId, version: version.current } : {}),
      warehouseId, supplierId,
      ...(invoiceNo.trim() ? { supplierInvoiceNo: invoiceNo.trim() } : {}),
      ...(invoiceDate ? { invoiceDate } : {}),
      // M2: the full form always says what it shows (a day, or null = automatic); the quick form has no due date and sends none (automatic)
      ...(full ? { dueDate: dueDatePayload(due), supplierInvoiceDate: supplierDate || null } : {}),
      // T013: always said; a body without it is an older page's
      receiptMode: later ? "later" as const : "immediate" as const, expectedArrivalDate: later ? arrival || null : null,
      ...(currency === "USD" && typed(rate) ? { exchangeRate: typed(rate) } : {}),
      ...(orderId ? { orderId } : {}),
      ...(notes.trim() ? { notes: notes.trim() } : {}),
      lines: lines.map((l) => ({
        itemId: l.itemId, unitId: l.unitId, qty: typed(l.qty), unitCost: typed(l.unitCost),
        ...(l.discount.trim() ? { discountPercent: typed(l.discount) } : {}), ...(l.taxId ? { taxId: l.taxId } : {}),
        // a later purchase: the batch is written when it arrives
        ...(l.batchNo.trim() && !later ? { batchNo: l.batchNo.trim() } : {}), ...(l.expiryDate && !later ? { expiryDate: l.expiryDate } : {}),
        ...(l.orderLineId ? { orderLineId: l.orderLineId } : {}), 
        // on EVERY line, null = the invoice's: a body without it is an older page's (ref 44)
        warehouseId: ownOf(l) ?? null,
      })),
      extraCosts: extras.filter((x) => x.amount.trim() !== "").map((x) => ({
        ...(x.description.trim() ? { description: x.description.trim() } : {}), amount: typed(x.amount), paidBy: x.paidBy, ...(x.paidBy === "cash" && x.cashAccountId ? { cashAccountId: x.cashAccountId } : {}),
      })),
      payments: payments(),
    };
  }

  /** What the post would leave on the supplier's account: the invoice less what is paid now, and the extra costs he paid (pounds, at the invoice's rate). */
  function onCredit(): bigint {
    const cents = (v: string) => parseUnits(typed(v) || "0", 2) ?? BigInt(0);
    const his = extras.filter((x) => x.paidBy === "supplier").reduce((a, x) => a + cents(x.amount), BigInt(0));
    const perUnit = currency === "USD" ? parseUnits(effectiveRate || "0", 4) ?? BigInt(0) : BigInt(10000);
    const paid = payMode === "credit" ? BigInt(0) : payMode === "paid" ? totals.total : cents(payAmount);
    return totals.total - paid + (perUnit > BigInt(0) ? (his * BigInt(10000)) / perUnit : BigInt(0));
  }
  /** Something is paid but from no box: said for a draft too, which would be saved without the payment and reopen as all on credit. */
  function boxError(): Record<string, string> | null {
    if (payMode === "credit" || box || !warehouseId) return null;
    return usableBoxes.length === 0 ? { payment: t("noBox", { currency }) } : { pay_box: at.chooseBox };
  }

  /** The screen's own checks before anything is sent: a line without a price or a percent the column cannot hold says so on the line. */
  function localErrors(): PurchaseErrors | null {
    const out: PurchaseErrors = { ...NO_PURCHASE_ERRORS, fields: {}, lines: {} };
    if (!warehouseId) out.fields.warehouse_id = at.chooseWarehouse;
    if (!supplierId) out.fields.supplier_id = t("field.supplier");
    if (lines.length === 0) out.form = t("field.noLines");
    lines.forEach((l, i) => {
      const problems: string[] = [];
      if (!(Number(typed(l.qty)) > 0)) problems.push(t("field.qty"));
      if (typed(l.unitCost) === "" || !(Number(typed(l.unitCost)) >= 0)) problems.push(t("field.cost"));
      if (percentToFraction(l.discount) === null) problems.push(t("field.discount"));
      if (l.trackBatches && !later && (!l.batchNo.trim() || !l.expiryDate)) problems.push(t("field.batch"));
      if (ownOf(l) && !places.some((w) => w.id === ownOf(l))) problems.push(at.chooseWarehouse);
      if (problems.length) out.lines[i + 1] = problems.join(" · ");
    });
    if (payMode === "part" && !(Number(typed(payAmount)) > 0)) out.fields.payment = t("field.payAmount");
    if (currency === "USD" && badNumber(rate)) out.fields.exchange_rate = t("field.rate");
    const dueProblem = full ? dueDateProblem(due, dueFrom(supplierDate, invoiceDate), today) : null;
    if (dueProblem) out.fields.due_date = dueProblem === "before" ? t("field.dueBefore") : dueProblem === "tooFar" ? t("field.dueTooFar") : t("field.dueInvalid");
    const dateProblem = full ? supplierDateProblem(supplierDate, invoiceDate, today) : null;
    if (dateProblem) out.fields.supplier_invoice_date = tp(`supplier_invoice_date.${dateProblem === "tooOld" ? "too_old" : dateProblem}`);
    extras.forEach((x) => { if (badNumber(x.amount)) out.fields.extras = t("field.extraAmount"); });
    Object.assign(out.fields, boxError());
    return out.form || Object.keys(out.fields).length || Object.keys(out.lines).length ? out : null;
  }

  function failed(res: ActionResult<unknown> | undefined | null, stale = false) {
    // the answer was lost (M-2): the invoice may be recorded already; the same press again is safe (same request id), but say where to look
    if (!res) { setLost(true); return setErrors({ ...NO_PURCHASE_ERRORS, form: stale ? `${te("staleVersion")} ${t("checkListStale")}` : `${te("network")} ${t("checkList")}` }); }
    setLost(false);
    version.current = nextVersion(res, draftId, version.current);
    if (doc.refused(res)) {
      // an earlier press is an invoice already, with other content: this one was not recorded, and the next press is an invoice of its own. A
      // draft a colleague changed stays this invoice: the next press puts what is on the screen in its place
      const kept = draftOf(res);
      if (!kept) settled();
      setDraftId(kept ?? "");
      return setErrors(NO_PURCHASE_ERRORS);
    }
    const draft = draftOf(res);
    if (draft) setDraftId(draft);
    const names = new Map(lines.map((l) => [l.itemId, l.itemName]));
    setErrors(purchaseErrorsOf(tp, te, res, { currency, shown: SHOWN, itemName: (id) => names.get(id) }));
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current) return;
    settlePayBox();
    const local = localErrors();
    if (local) return setErrors(local);
    const body = invoiceBody();
    busy.current = true;
    setPending("post");
    let stale = false;
    const res = await cash.ask(confirmPurchaseAction, (i, d) => ({ ...i, invoice: { ...i.invoice, id: d.id, version: d.version } }))({ companyId, invoice: { ...body, requestId: doc.get() }, postRequestId: (postId.current ??= crypto.randomUUID()) })
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    busy.current = false;
    setPending(null);
    if (res?.ok) {
      if (res.data.draftId) { setDraftId(res.data.draftId); version.current = res.data.version; }
      if (res.data.failed) return failed(res.data.failed);
      created();
      const p = (res.data.post ?? {}) as { id?: string; number?: string; price_suggestions?: PriceSuggestion[]; replayed?: boolean; receipt_mode?: string };
      const waits = p.receipt_mode === "later";
      settled();
      setLost(false);
      setPosted({ id: String(p.id ?? res.data.draftId), number: String(p.number ?? ""), suggestions: Array.isArray(p.price_suggestions) ? p.price_suggestions : [],
        replayed: p.replayed === true, later: waits });
      const doc = { id: String(p.id ?? res.data.draftId), label: String(p.number ?? ""), href: carryBranch(`/${companyId}/purchases/invoices/${p.id ?? res.data.draftId}`, window.location.search) };
      notify.success(p.replayed === true ? t("postedAgain", { number: String(p.number ?? "") }) : (waits ? tr : t)("posted", { number: String(p.number ?? "") }), { doc });
      notify.warnings(res.warnings.map((w) => purchaseWarning(tp, w)), doc, { op: "post" });
      router.refresh();
      return;
    }
    failed(res, stale);
  }

  async function saveDraft() {
    if (busy.current) return;
    settlePayBox();
    const noBox = boxError();
    if (noBox) return setErrors({ ...NO_PURCHASE_ERRORS, fields: noBox });
    const body = invoiceBody();
    busy.current = true;
    setPending("draft");
    let stale = false;
    const res = await savePurchaseDraftAction({ companyId, invoice: { ...body, requestId: doc.get() } })
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    busy.current = false;
    setPending(null);
    if (res?.ok) {
      settled();
      created();
      const { id = "", status } = (res.data ?? {}) as { id?: string; status?: string };
      // an earlier press posted it: its page says so itself, never «the draft was saved»
      if (status !== "posted") notify.success(t("draftSaved"));
      router.push(carryBranch(`/${companyId}/purchases/invoices/${id}`, window.location.search));
      return;
    }
    failed(res, stale);
  }

  // ------------------------------------------------------------------ after the post
  if (posted) {
    return (
      <Stack gap="lg">
        <Text testId="purchase-posted">{posted.replayed ? t("postedAgain", { number: posted.number }) : (posted.later ? tr : t)("posted", { number: posted.number })}</Text>
        <Actions>
          {posted.later && can.receive ? <Button icon="box" href={carryBranch(receiveHref(companyId, posted.id), window.location.search)}>{tr("receive")}</Button> : null}
          {can.openInvoice ? <Button variant="ghost" href={carryBranch(`/${companyId}/purchases/invoices/${posted.id}`, window.location.search)}>{t("openInvoice")}</Button> : null}
          {back ? <Button variant="ghost" href={back}>{t("returnBack")}</Button> : null}
        </Actions>
        {can.prices && posted.suggestions.length > 0 ? (
          <PriceSuggestions companyId={companyId} suggestions={posted.suggestions} canEdit={can.itemsManage} usdRate={usdRate}
            names={new Map(lines.map((l) => [`${l.itemId}:${l.unitId}`, `${l.itemName} — ${l.units.find((u) => u.unitId === l.unitId)?.name ?? ""}`]))} />
        ) : null}
        <Actions>
          <Button variant="primary" icon="plus" onClick={onAnother}>
            {mode === "quick" ? t("another") : t("anotherFull")}
          </Button>
          <Button href={carryBranch(`/${companyId}/purchases/payables`, window.location.search)}>{t("toPayables")}</Button>
        </Actions>
      </Stack>
    );
  }

  // the draft of this address is done: after a post the page is read again under the panel above, and an old link opens here
  if (draft && draft.status !== "draft") {
    return (
      <Alert tone="info" action={can.openInvoice ? <Button variant="ghost" href={hrefWithBranch(`/${companyId}/purchases/invoices/${draft.id}`, place.shell)}>{t("openInvoice")}</Button> : undefined}>
        {draft.status === "posted" ? t("postedAgain", { number: draft.number ?? "" }) : tp("code.draftCancelled")}
      </Alert>
    );
  }

  const supplierOptions = suppliers.filter((s) => s.isActive || s.id === supplierId).map((s) => ({ value: s.id, label: s.name, hint: s.code }));
  const lineError = (l: Line) => errors.lines[lines.indexOf(l) + 1];
  const unitName = (l: Line) => l.units.find((u) => u.unitId === l.unitId)?.name ?? "";
  const dirty = lines.length > 0 && !pending;

  return (
    <>
    <Form onSubmit={submit} gap="lg">
      <LeaveGuard when={dirty} messages={ui.leave} />
      <RecordedBefore answer={doc.earlier} onNew={onAnother} list={can.openInvoice ? `/${companyId}/purchases/invoices` : undefined} open={can.openInvoice ? (id) => `/${companyId}/purchases/invoices/${id}` : undefined} />
      <ErrorAlert testId="purchase-error" error={errors.form} action={errors.refusal ? <FixLink fix={recordFix(errors.refusal, { supplierId })} refusal={recordFix(errors.refusal, { supplierId }) ? null : errors.refusal} />
          : lost && can.openInvoice ? <Button variant="ghost" href={`/${companyId}/purchases/invoices`}>{t("openList")}</Button> /* branch-free: he looks for one invoice, whatever its branch */ : undefined} />
      {supplier && !supplier.isActive ? <Alert tone="warning" action={<FixLink fix={{ id: "supplier", recordId: supplier.id }} />}>{t("supplierStopped")}</Alert> : null}

      <Card>
        <Stack>
          <SearchSelect label={t("supplier")} options={supplierOptions} messages={ui.select} value={supplierId} placeholder={t("supplierPick")}
            onChange={(v) => { edited(); chooseSupplier(v); if (!full) setOrderId(""); }} error={errors.fields.supplier_id} />
          {can.manageSuppliers
            ? <Button type="button" variant="ghost" icon="plus" onClick={() => setQuickAdd(true)}>{ts("quickTitle")}</Button>
            : <Text variant="meta">{ts("whoCanAdd")}</Text>}
          {suppliers.length === 0 && !can.manageSuppliers ? <Alert tone="info">{ts("none")}</Alert> : null}
          {warehouses.length > 1 || full || (warehouses.length > 0 && !warehouseId) ? (
            <Select label={t("warehouse")} value={warehouseId} onChange={(e) => { edited(); chooseWarehouse(e.target.value); }} error={errors.fields.warehouse_id}
              hint={at.warehouseHint(warehouseId, warehouses)}
              options={[...(warehouseId ? [] : [{ value: "", label: at.chooseWarehouse }]), ...warehouses.map((w) => ({ value: w.id, label: at.label(w.name, w.branchId) }))]} />
          ) : null}
          {warehouses.length === 0 ? <Alert tone="warning" action={<FixLink fix={{ id: "warehouses" }} />}>{t("noWarehouse")}</Alert> : null}
          {full ? (
            <InvoiceHeaderFields invoiceNo={invoiceNo} supplierDate={supplierDate} invoiceDate={invoiceDate} rate={rate} currency={currency} today={today} usdRate={usdRate}
              dueDate={shownDueDate(due, dueFrom(supplierDate, invoiceDate), today, termsDays)} dueMode={dueDateMode(due)} termsDays={termsDays} onDueAuto={() => { edited(); setDue(AUTO_DUE); }}
              canRate={can.rateOverride} errors={errors.fields} onChange={(p) => { edited(); if (p.invoiceNo !== undefined) setInvoiceNo(p.invoiceNo); if (p.supplierDate !== undefined) setSupplierDate(p.supplierDate);
                if (p.invoiceDate !== undefined) setInvoiceDate(p.invoiceDate); if (p.rate !== undefined) setRate(p.rate);
                if (p.dueDate !== undefined) setDue(editDueDate(p.dueDate)); }} />
          ) : null}
          {order ? <Text variant="meta">{t("fromOrder", { number: order.number })}</Text> : null}
          {full ? <ReceiptModeFields later={later} arrival={arrival} errors={errors.fields} onChange={(p) => { edited(); if (p.later !== undefined) setLater(p.later); if (p.arrival !== undefined) setArrival(p.arrival); }} /> : null}
          {/* an open order of the chosen supplier to receive: its lines fill the invoice */}
          {full && !order && supplierId && openOrders.some((o) => o.supplierId === supplierId) ? (
            <Select label={t("order")} value={orderId} onChange={(e) => void chooseOrder(e.target.value)} error={errors.fields.order_id}
              options={[{ value: "", label: t("noOrder") }, ...openOrders.filter((o) => o.supplierId === supplierId).map((o) => ({ value: o.id, label: o.number }))]} />
          ) : null}
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>{t("items")}</Heading>
            <ItemPicker label={t("itemSearch")} query={finder.query} onQueryChange={finder.search} options={finder.options} loading={finder.looking}
              loadingLabel={t("searching")} emptyLabel={t("noMatch")} countLabel={ui.pickerCount} hint={t("itemSearchHint")} onPick={finder.pick} onEnter={finder.enter} disabled={!warehouseId} />
          {finder.note ? <Alert tone="warning">{finder.note}</Alert> : null}
          {unplaced.length > 0 ? <Alert tone="warning">{t("lineWarehouseReset", { items: [...new Set(unplaced.map((l) => l.itemName))].join(" · ") })}</Alert> : null}
          {lines.length === 0 ? <Text variant="meta">{t("noLinesYet")}</Text> : (
            <DataTable label={t("items")} rows={lines} rowKey={(l) => l.key} editable gridFrom={several ? "xl" : "lg"} rowError={lineError} errorSummary={ui.tableErrors}
              rowAttrs={(l) => ({ "data-testid": `pline-${l.itemCode}` })}
              columns={[
                { key: "item", header: t("item"), kind: "name", cell: (l) => <bdi>{l.itemName}</bdi> },
                { key: "unit", header: t("unit"), size: "m", cell: (l) => (l.units.length > 1 && !l.orderLineId
                  ? <Select label={t("unit")} value={l.unitId} onChange={(e) => patch(l.key, { unitId: e.target.value })} options={l.units.map((u) => ({ value: u.unitId, label: u.name }))} />
                  : unitName(l)) },
                { key: "qty", header: t("qty"), kind: "num", size: "s", cell: (l) => <CellInput label={t("qtyOf", { item: l.itemName })} value={l.qty} inputMode="decimal" dir="ltr"
                  onChange={(e) => patch(l.key, { qty: e.target.value })} /> },
                { key: "cost", header: t("price", { currency }), kind: "num", size: "m", cell: (l) => <CellInput label={t("priceOf", { item: l.itemName })} value={l.unitCost}
                  inputMode="decimal" dir="ltr" onChange={(e) => patch(l.key, { unitCost: e.target.value })} /> },
                { key: "discount", header: t("discount"), kind: "num", size: "s", hidden: !full, cell: (l) => <CellInput label={t("discountOf", { item: l.itemName })}
                  value={l.discount} inputMode="decimal" dir="ltr" placeholder="0" onChange={(e) => patch(l.key, { discount: e.target.value })} /> },
                { key: "tax", header: t("tax"), size: "m", hidden: !full || taxes.every((x) => !x.active), cell: (l) => <Select label={t("taxOf", { item: l.itemName })} value={l.taxId}
                  onChange={(e) => patch(l.key, { taxId: e.target.value })} options={[{ value: "", label: t("noTax") }, ...taxes.filter((x) => x.active || x.id === l.taxId).map((x) => ({ value: x.id, label: `${x.rate}%${x.inclusive ? ` ${t("inclusive")}` : ""}` }))]} /> },
                { key: "batch", header: t("batch"), size: "l", hidden: later || !lines.some((l) => l.trackBatches), cell: (l) => (l.trackBatches ? (
                  <Stack>
                    <CellInput label={t("batchOf", { item: l.itemName })} value={l.batchNo} dir="ltr" onChange={(e) => patch(l.key, { batchNo: e.target.value })} />
                    <CellInput label={t("expiryOf", { item: l.itemName })} type="date" value={l.expiryDate} dir="ltr" onChange={(e) => patch(l.key, { expiryDate: e.target.value })} />
                  </Stack>
                ) : "") },
                { key: "warehouse", header: t("lineWarehouse"), size: "m", hidden: !several, cell: (l) => {
                  const own = ownOf(l) ?? warehouseId, known = places.some((w) => w.id === own);
                  return <Select label={t("warehouseOf", { item: l.itemName })} labelHidden value={known ? own : ""} onChange={(e) => patch(l.key, { warehouseId: e.target.value || undefined })}
                    options={[...(known ? [] : [{ value: "", label: at.chooseWarehouse }]), ...places.map((w) => ({ value: w.id, label: w.name }))]} />;
                } },
                { key: "total", header: t("lineTotal"), kind: "num", cell: (l) => { const a = amountsOf(l); return <bdi dir="ltr">{a ? money(centsText(a.total), currency) : "—"}</bdi>; } },
                { key: "remove", header: t("remove"), kind: "actions", cell: (l) => <Button type="button" variant="ghost" icon="trash" onClick={() => { edited(); setLines((ls) => ls.filter((x) => x.key !== l.key)); }}>{t("remove")}</Button> },
              ]} />
          )}
          {later && lines.some((l) => l.trackBatches) ? <Text variant="meta">{tr("batchLater")}</Text> : null}
          {lines.some((l) => l.discount.trim() !== "") ? <Text variant="meta">{t("discountNote")}</Text> : null}
        </Stack>
      </Card>

      {full ? (
        <ExtrasCard extras={extras} onChange={(xs) => { edited(); setWarehouseId(warehouseId); setExtras(xs); }} boxes={sdgBoxes} newKey={nextKey} error={errors.fields.extras}
          shares={extraCents > BigInt(0) ? lines.map((l, i) => ({ key: l.key, item: l.itemName, amount: centsText(shares[i] ?? BigInt(0)) })) : []} />
      ) : null}

      <Card>
        <Stack>
          <Heading>{t("payment")}</Heading>
          <RadioGroup legend={t("payLegend")} name="pay-mode" value={payMode} onChange={(v) => { edited(); setPayMode(v as PayMode); }}
            options={[{ value: "paid", label: t("payPaid") }, { value: "credit", label: t("payCredit") }, ...(full ? [{ value: "part", label: t("payPart") }] : [])]} />
          {payMode !== "credit" ? (
            !warehouseId ? <Text variant="meta">{at.chooseWarehouse}</Text> : usableBoxes.length === 0 ? <Alert tone="warning" action={<FixLink fix={{ id: "cash" }} />}>{t("noBox", { currency })}</Alert> : (
              <Row>
                <Select label={t("box")} value={box?.id ?? ""} error={errors.fields.pay_box} onChange={(e) => { setWarehouseId(warehouseId); setPayBox(e.target.value); }} options={[...(box ? [] : [{ value: "", label: at.chooseBox }]), ...usableBoxes.map((b) => ({ value: b.id, label: b.name }))]} />
                {payMode === "part" ? <TextInput label={t("payAmount", { currency })} value={payAmount} onChange={(e) => { setWarehouseId(warehouseId); settlePayBox(); setPayAmount(e.target.value); }} inputMode="decimal" dir="ltr" error={errors.fields.payment} /> : null}
                {box?.kind === "bank" ? <TextInput label={t("reference")} value={reference} onChange={(e) => setReference(e.target.value)} maxLength={120} dir="ltr" /> : null}
              </Row>
            )
          ) : <Text variant="meta">{t("creditNote")}</Text>}
          <FieldError>{payMode !== "part" ? errors.fields.payment : null}</FieldError>
          {full ? <TextInput label={t("notes")} value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={1000} /> : null}
        </Stack>
      </Card>

      <Card tone="ice">
        <Stack>
          <Row>
            <Text>{t("subtotal")}: <bdi dir="ltr">{money(centsText(totals.gross), currency)}</bdi></Text>
            {totals.discount > BigInt(0) ? <Text>{t("discountTotal")}: <bdi dir="ltr">{money(centsText(totals.discount), currency)}</bdi></Text> : null}
            {totals.tax > BigInt(0) ? <Text>{t("taxTotal")}: <bdi dir="ltr">{money(centsText(totals.tax), currency)}</bdi></Text> : null}
          </Row>
          <Text testId="purchase-total">{t("total")}: <strong><bdi dir="ltr">{money(centsText(totals.total), currency)}</bdi></strong></Text>
          {currency === "USD" && effectiveRate ? (
            <Text variant="meta">{t("inPounds", { amount: money(centsText(toBase(totals.total, effectiveRate) ?? BigInt(0)), "SDG"), rate: effectiveRate })}</Text>
          ) : currency === "USD" ? <Alert tone="warning" action={<FixLink fix={{ id: "rate" }} />}>{t("rateMissing")}</Alert> : null}
          {extraCents > BigInt(0) ? <Text variant="meta">{t("extrasTotal", { amount: money(centsText(extraCents), "SDG") })}</Text> : null}
        </Stack>
      </Card>

      {can.debts && supplier?.creditLimit ? <SupplierCreditNotice key={supplier.id} companyId={companyId} supplierId={supplier.id} limit={supplier.creditLimit} currency={currency} adding={onCredit()} /> : null}

      <Actions>
        <Button variant="primary" type="submit" block pending={pending === "post"} pendingLabel={t("posting")} disabled={pending !== null || lines.length === 0 || !supplierId}>
          {full ? t("post") : t("postQuick")}
        </Button>
        {full ? <Button type="button" data-saves onClick={() => { if (!stopAtUnreadDate()) void saveDraft(); }} pending={pending === "draft"} disabled={pending !== null || lines.length === 0 || !supplierId}>{t("saveDraft")}</Button> : null}
        {full ? null : <Button variant="ghost" href={hrefWithBranch(`/${companyId}/purchases/invoices/new`, place.shell)}>{tr("quickLink")}</Button>}
        {back ? <Button variant="ghost" href={back}>{t("returnBack")}</Button> : null}
      </Actions>

    </Form>
      {cash.dialog}
      {/* final fix wave: the quick-add dialog holds a <form> of its own, so it is rendered after this form, never inside it: a nested
          <form> lost the «أضف واختره» submit (the dialog closed, the supplier was not chosen; e2e purchases.spec) */}
      {can.manageSuppliers && quickAdd ? (
        <SupplierQuickAdd companyId={companyId} once={addOnce} open={quickAdd} onClose={() => setQuickAdd(false)}
          onAdded={(s, before) => { notify.saved(t("supplierAdded", { name: s.name }), !!before, { id: s.id, label: s.name, href: carryBranch(`/${companyId}/purchases/suppliers/${s.id}`, window.location.search) }); setSuppliers((xs) => [...xs, s]); chooseSupplier(s.id, [...suppliers, s]); setQuickAdd(false); }} />
      ) : null}
    </>
  );
}

function orderLines(o: OrderDetail): Line[] {
  // T013: what a posted later purchase already brings is not bought twice
  const awaited = (l: OrderDetail["lines"][number]) => Number((l.qty - l.receivedQty - (l.inTransitQty ?? 0)).toFixed(6));
  return o.lines.filter((l) => awaited(l) > 0).map((l) => ({
    key: nextKey(), itemId: l.itemId, itemCode: l.itemCode, itemName: l.itemName, units: [{ unitId: l.unitId, name: l.unitName, factor: String(l.factor) }], unitId: l.unitId,
    qty: String(awaited(l)), unitCost: l.unitCost === null ? "" : String(l.unitCost), discount: "", taxId: "", batchNo: "",
    expiryDate: "", trackBatches: l.trackBatches, orderLineId: l.id,
  }));
}

function initialLines(draft: PurchaseInvoiceDetail | null | undefined, order: OrderDetail | null | undefined): Line[] {
  if (draft) {
    return draft.lines.map((l) => ({
      key: nextKey(), itemId: l.itemId, itemCode: l.itemCode, itemName: l.itemName, units: [{ unitId: l.unitId, name: l.unitName, factor: String(l.factor) }], unitId: l.unitId,
      qty: String(l.qty), unitCost: String(l.unitCost), discount: fractionToPercent(l.discount), taxId: l.taxId ?? "", batchNo: l.batchNo ?? "", expiryDate: l.expiryDate ?? "",
      trackBatches: l.trackBatches, orderLineId: l.orderLineId ?? undefined, warehouseId: l.warehouseId === draft.warehouseId ? undefined : l.warehouseId,
    }));
  }
  return order ? orderLines(order) : [];
}

/**
 * PurchaseInvoiceForm that opens empty on the next visit after a successful create (FreshForm, final fix wave 2). «فاتورة أخرى» is the same
 * start: a new FreshForm, so nothing of the last invoice stays and leaving half-way no longer rebuilds the second. An address that names a draft
 * or an order is left for the plain one instead (the page keys the form on them): that order opened again later receives its rest.
 */
export function PurchaseInvoiceForm(props: Omit<Parameters<typeof PurchaseInvoiceFormBody>[0], "onAnother">) {
  const [again, another] = useStartOver(!!(props.draft || props.order));
  return (
    <FreshForm key={again}>
      <PurchaseInvoiceFormBody {...props} onAnother={another} />
    </FreshForm>
  );
}
