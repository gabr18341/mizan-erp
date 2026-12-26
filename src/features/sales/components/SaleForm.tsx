"use client";

import { nextVersion, recordedIn, requestConflict } from "@/lib/actions/recorded-read";
import { useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import type { FormEvent, SetStateAction } from "react";
import { useNegativeCash } from "@/components/NegativeCash";
import { Alert, ErrorAlert, FieldError, WarningAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { FileInput } from "@/components/ui/FileInput";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { hasEdits } from "@/components/ui/leave-guard-model";
import { DataTable } from "@/components/ui/DataTable";
import { KpiCard } from "@/components/ui/KpiCard";
import { Select, TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import { fetchLookup } from "@/features/inventory/components/lookup-client";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { useStartOver } from "@/lib/hooks/useStartOver";
import { placeLabel, usePlace } from "@/lib/hooks/usePlace";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { LookupItem } from "@/types/inventory";
import type { CashBoxRef, CustomerRow, CustomerType, PaymentMethod, SaleDraft, SalePriceList, SaleTax, WarehouseRef } from "@/types/sales";
import { cancelSaleDraftAction, confirmSaleAction, postSaleDraftAction, saleRefsAction, uploadPaymentAttachmentAction } from "../actions";
import { ATTACHMENT_TYPES, attachmentProblem } from "../attachment";
import { money } from "./format";
import { customerOptions } from "./customer-options";
import { parseUnits } from "@/lib/money/decimal-text";
import type { SaleApprovalNeed } from "./SaleApproval";
import {
  applyListPrices, boxesFor, creditRefusal, customerListId, isZeroAmount, payPartHelps, payPartNow, paymentPlan, rebox, saleFigures,
} from "./sale-model";
import type { SaleLine, SalePayment, TaxRef, UsdTender } from "./sale-model";
import { lineErrorsByKey, markRepriceFailed, repriceCodes, repriceLines } from "./sale-lines-model";
import { NO_SALES_ERRORS, salesErrorsOf, salesWarningMessage } from "./sales-errors";
import { dropPosted, dropSale, keepSale, parseSale, stashKey } from "./sale-stash";
import { thawStash } from "./sale-stash-drop";
import type { SaleStash, StashScope } from "./sale-stash";
import { FixBack } from "@/lib/nav/fix-scope";
import { lazyRetry } from "@/components/ui/lazy-retry";

import type { SalesErrors } from "./sales-errors";
import { carryBranch, hrefWithBranch } from "@/lib/branch/current-branch";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";

const METHODS: PaymentMethod[] = ["cash", "bank", "credit", "cash_usd"];
// «أضف عميلاً» opens rarely: its dialog is loaded on the first click, not with the form (review M12, bundle margin)
const CustomerQuickAdd = lazyRetry(() => import("./CustomerQuickAdd").then((m) => m.CustomerQuickAdd));
// the "fix it there" links of a refusal or a missing prerequisite: loaded only when one is shown (same reason)
// the manager's PIN dialog opens only on a refusal that needs an approval: mounted (and loaded) only then
// a part that fails to download says so in its place with «أعد المحاولة»; the form keeps its lines (nav N1 review N1, lazyRetry)
const SaleApproval = lazyRetry(() => import("./SaleApproval").then((m) => m.SaleApproval));
const CreditFix = lazyRetry(() => import("./SaleFixLinks").then((m) => m.CreditFix));
const CustomerSetupFix = lazyRetry(() => import("./SaleFixLinks").then((m) => m.CustomerSetupFix));
// the item picker and the line grid are a part of their own (Task 7: reused by the quotes, bundle margin): the lines show read-only while
// it loads (also in the server HTML) and under «أعد المحاولة» if it fails, as the stock draft editors do (nav N4a re-review N2)
const SaleLinesEditor = lazyRetry(() => import("./SaleLinesEditor").then((m) => m.SaleLinesEditor));
const sameAmount = (a: string, b: string) => parseUnits(a, 4) === parseUnits(b, 4);
/** The fields this form marks itself; any other refusal is said in the banner. */
const SHOWN = ["discount", "customer_id", "warehouse_id", "payments", "customer_po_number"] as const;
let seq = 0;
const nextKey = () => `k${++seq}`;
const noSubscribe = () => () => {};
type Tokens = { discount_token?: string; credit_token?: string };
type Saved = { id: string; number: string | null; replayed?: true };

/**
 * The back-office sales invoice (PRD 04 §4): warehouse, customer, items (search or scan), an invoice discount, several payments (cash,
 * Bankak with its transaction number and receipt image, credit, dollars) and ONE «اعتمد البيع» that saves and posts.
 * - The total is the SERVER's (E4-C1): prices from the customer's price list (S21, re-read when the customer changes), the item's tax
 *   (S22), the invoice discount spread like the server; a line the form cannot price (no list price, no dollar rate) is marked and the
 *   sale is not sent.
 * - A refusal leaves ONE draft: the next press saves that same draft again (E4-I4); «ألغِ المسودة» cancels it for a member who may.
 * - A discount above the branch limit or a credit over the limit opens the manager's PIN (approval_request_v2) and posts the same draft
 *   with the token (E4-I1); the server's codes are said on their field, line or payment (E4-I2); warnings go to the invoice page (I3).
 * A second press while the first is in flight is ignored, and the request id makes a retry find the same invoice: one sale, never two.
 */
function SaleFormBody({ companyId, warehouses, customers, boxes, taxes, priceLists, usd: usdAtLoad, draft, stoppedWarehouse = null, initialWarehouseId, place, canCancelDraft, canManageCustomers = false, canCollect = false, canRates = false, canAccounts = false, initialCustomerId, stashScope = null, defaultCustomerType = "individual", onAnother }: {
  companyId: string; warehouses: WarehouseRef[]; customers: CustomerRow[]; boxes: CashBoxRef[]; taxes: SaleTax[]; priceLists: SalePriceList[];
  /** the dollar rate in force and the rounding step (null = no rate: the dollar method is not offered) */
  usd: UsdTender | null;
  /** a draft reopened from the list (I-2): the form continues it (its id is saved again) */
  draft?: SaleDraft | null;
  /** the draft's warehouse when it is not among `warehouses` any more (stopped): named and refused here, never replaced silently */
  stoppedWarehouse?: { id: string; name: string; branchId: string } | null;
  /** the warehouse a new invoice starts in (R42/O36: the current branch's sales warehouse; with «all branches» the main branch's) */
  initialWarehouseId: string;
  /** the document's branch (R42) and the branches' names: the form starts on that branch's own, or on none and says so */
  place: DocumentPlace;
  /** sales.invoice.cancel: may cancel the draft a refused sale left */
  canCancelDraft: boolean;
  /** sales.customers.manage: «أضف عميلاً» next to the customer, and «عدّل حد الائتمان» on a credit refusal (nav round N1) */
  canManageCustomers?: boolean;
  /** M5: the type a customer added here starts with (the company's activity: wholesale = company) */
  defaultCustomerType?: CustomerType;
  /** sales.receipt.post: «حصّل من العميل» on a credit refusal (nav round N1) */
  canCollect?: boolean;
  /** rates.manage: «أدخل سعر الدولار اليوم» opens the shell's rate dialog (nav round N1) */
  canRates?: boolean;
  /** accounting.accounts.manage: «أضف خزينة دولار» links to the boxes (nav round N1) */
  canAccounts?: boolean;
  /** ?customer=<id> from the customer's page («فاتورة جديدة لهذا العميل»): chosen when the form starts without a draft */
  initialCustomerId?: string | null;
  /** whose kept sale this form may keep and offer back (review N3 I-1): the signed-in member and the shell's branch; null = keep nothing */
  stashScope?: StashScope | null;
  /** «ابدأ مستنداً جديداً» after a colleague posted this very sale */
  onAnother: () => void;
}) {
  const t = useTranslations("sales.sale");
  const tm = useTranslations("sales.methods");
  const ts = useTranslations("sales.errors");
  const ti = useTranslations("sales.invoice");
  const tc = useTranslations("sales.customers");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const at = usePlace(place);
  const router = useRouter();
  const notify = useNotify();
  const cash = useNegativeCash();
  const form = useActionForm(cash.ask(confirmSaleAction, (i, d) => ({ ...i, draftId: d.id, version: d.version })));
  const created = useFormCreated();
  /**
   * This sale's ids (sale-stash.ts), made on first use and kept through a leave, a reload and «أكمل ما كتبت». ONE request id whatever is
   * edited: after a lost answer the server gives the first invoice back when nothing changed, and says «conflict» when something did,
   * where a new id would record a second sale. A new one only once the server's answer has settled the old (settle, discardDraft).
   */
  const ids = useRef<{ saleId: string | null; requestId: string | null; maybe?: boolean }>({ saleId: null, requestId: null });
  const inFlight = useRef(false);
  const [locked, setLocked] = useState(false);
  // every active customer the member sees, dollar customers too: their invoice is in dollars (A11, nav round N1); plus the ones added here
  const [added, setAdded] = useState<CustomerRow[]>([]);
  const allCustomers = useMemo(() => [...customers, ...added.filter((a) => !customers.some((c) => c.id === a.id))], [customers, added]);
  // memoized: the pickers keep the same options while the sale's lines change (their folded search text stays cached)
  const cashLabel = t("cashCustomer");
  const customerChoices = useMemo(() => customerOptions(allCustomers, { cashLabel }), [allCustomers, cashLabel]);
  const warehouseChoices = useMemo(() => warehouses.map((w) => ({ value: w.id, label: placeLabel(place, w.name, w.branchId), hint: w.code })), [warehouses, place]);
  const [quickAdd, setQuickAdd] = useState(false);
  /** the draft whose cancel had no answer */
  const cancelLost = useRef<string | null>(null);
  /** the version of the draft this form holds (updated_at): a colleague's change after it is refused and said, never replaced unseen */
  const version = useRef<string | undefined>(draft?.updatedAt);
  const addOnce = useCreateOnce();
  /**
   * a credit refusal: what the banner offers (nav round N1, review I1): «حصّل من العميل» only when he owes or is overdue (creditRefusal),
   * «عدّل حد الائتمان» for holders, «ادفع الباقي الآن» when this sale alone is above the limit
   */
  const [credit, setCredit] = useState<(ReturnType<typeof creditRefusal> & { payPart: boolean }) | null>(null);
  /** the server's customer_id/branch_not_allowed: «افتح فروع العميل» for holders */
  const [branchFix, setBranchFix] = useState(false);
  /** the quick-add's «أُضيف العميل…»: its own line, so a repricing notice does not replace it (review M5) */
  const [needCustomer, setNeedCustomer] = useState(false);
  // null = not chosen yet: a new sale follows the shell's branch (Next keeps this page alive) until any edit (`edited`) or a choice
  const [pickedWarehouse, setWarehouseId] = useState<string | null>(draft?.warehouseId ?? null);
  const warehouseId = pickedWarehouse ?? initialWarehouseId;
  const stopped = stoppedWarehouse?.id === warehouseId ? stoppedWarehouse : null;
  const branchId = (stopped ?? warehouses.find((w) => w.id === warehouseId))?.branchId ?? null;
  const [customerId, setCustomerId] = useState(draft && allCustomers.some((c) => c.id === draft.customerId) ? draft.customerId
    : !draft && initialCustomerId && allCustomers.some((c) => c.id === initialCustomerId) ? initialCustomerId
    : allCustomers.find((c) => c.isCash)?.id ?? allCustomers[0]?.id ?? "");
  const customer = allCustomers.find((c) => c.id === customerId);
  /** the invoice's currency is the customer's (decision D of migration 20270112000002) */
  const currency = customer?.currency ?? "SDG";
  const fmt = (v: string) => money(v, currency);
  const listId = customerListId(customer?.priceListId, priceLists) ?? undefined;
  const [lines, setLines] = useState<SaleLine[]>(() => (draft?.lines ?? []).map((l) => ({ ...l, key: nextKey(), priceIssue: null, warehouseId: l.warehouseId && l.warehouseId !== draft?.warehouseId ? l.warehouseId : undefined })));
  /** T012: the goods stay, reserved, and leave against delivery notes */
  const [later, setLater] = useState(draft?.deliveryMode === "later");
  const [payments, setPayments] = useState<SalePayment[]>(() => (draft && draft.payments.length > 0
    ? draft.payments.map((p) => ({ ...p, key: nextKey(), auto: false }))
    : [{ key: nextKey(), method: "cash" as const, amount: "", auto: true, cashAccountId: boxesFor("cash", boxes, branchId, currency)[0]?.id ?? "", reference: "", attachmentPath: null }]));
  // the warehouse followed the shell to another branch: the untouched payment takes that branch's box, as after a choice by hand
  const [boxesOf, setBoxesOf] = useState(branchId);
  if (boxesOf !== branchId) {
    setBoxesOf(branchId);
    setPayments((ps) => rebox(ps, boxes, branchId, currency));
  }
  const [discount, setDiscount] = useState(draft && Number(draft.discount) > 0 ? draft.discount : "");
  const [notes, setNotes] = useState(draft?.notes ?? "");
  /** T009: the number of the customer's own purchase order */
  const [po, setPo] = useState(draft?.customerPoNumber ?? "");
  const [usd, setUsd] = useState<UsdTender | null>(usdAtLoad);
  // the rate entered meanwhile (the shell's dialog refreshes the page): the form takes the new rate the server now reads
  const [usdProp, setUsdProp] = useState(usdAtLoad);
  if (usdProp?.rate !== usdAtLoad?.rate || usdProp?.step !== usdAtLoad?.step) {
    setUsdProp(usdAtLoad);
    setUsd(usdAtLoad);
  }
  const [taxList, setTaxList] = useState<SaleTax[]>(taxes);
  const pricing = (cur: "SDG" | "USD") => ({ currency: cur, rate: usd?.rate ?? null });
  /** the total the server computed when it differs from the form's (a tax changed while the form was open): the payments cover it (I-3) */
  const [serverTotal, setServerTotal] = useState<string | null>(null);
  const [problem, setProblem] = useErrorState<string | null>(null);
  // a reopened draft's payments come back as saved amounts (the draft does not record which one was filled by itself, R1-m-6)
  const [notice, setNotice] = useState<string | null>(null);
  const [reopened, setReopened] = useState(draft !== null && draft !== undefined);
  const [errors, setErrors] = useErrorState<SalesErrors>(NO_SALES_ERRORS);
  /** the payments as sent with the last refusal (a payment error names the n-th payment SENT) */
  const [sentPayments, setSentPayments] = useState<string[]>([]);
  const [repricing, setRepricing] = useState(false);
  const [repriceFailed, setRepriceFailed] = useErrorState(false);
  const [draftId, setDraftId] = useState<string | null>(draft?.id ?? null);
  const [savedSig, setSavedSig] = useState<string | null>(null);
  const [markSaved, setMarkSaved] = useState(!!draft);
  /** the invoice another user posted from this draft (R1-I-1): linked, never shown as this user's sale */
  const [elsewhere, setElsewhere] = useState<string | null>(null);
  /** …and it is this very sale (or could not be compared): every press is refused until he starts another */
  const [theirs, setTheirs] = useState(false);
  /** an earlier press may be an invoice already: said (what pressing does, the list) until he presses, whatever he edits meanwhile */
  const [warned, setWarned] = useErrorState(false);
  const [need, setNeed] = useState<SaleApprovalNeed | null>(null);
  /** a credit refusal's approval: the PIN dialog opens only when the user asks for it, so the banner's other ways stay reachable (N5) */
  const [creditNeed, setCreditNeed] = useState<SaleApprovalNeed | null>(null);
  const tokens = useRef<Tokens>({});
  const [uploading, setUploading] = useState<string | null>(null);
  const [uploadError, setUploadError] = useErrorState<string | null>(null);
  // the round trip (nav N1 review N6, nav N3): what is on screen is kept when the user leaves the form (a fix link, the menu) and offered
  // back when he returns to a blank form; a posted sale keeps nothing
  /** the invoice this sale became */
  const posted = useRef<string | null>(null);
  const scopeUser = stashScope?.userId ?? null;
  const scopeBranch = stashScope?.branch ?? "all";
  /** the scope this form last kept its sale under */
  const keptUnder = useRef<StashScope | null>(null);
  const onScreen = useRef<Omit<SaleStash, "at" | "userId" | "saleId" | "requestId" | "maybe" | "version"> | null>(null);
  // fetched in the background once the form is ready, so a refusal's dialog and links are there when needed (N1)
  useEffect(() => {
    const warm = () => { SaleLinesEditor.preload(); SaleApproval.preload(); CreditFix.preload(); CustomerSetupFix.preload(); };
    const w = window as Window & { requestIdleCallback?: (cb: () => void) => number; cancelIdleCallback?: (id: number) => void };
    if (w.requestIdleCallback) {
      const id = w.requestIdleCallback(warm);
      return () => w.cancelIdleCallback?.(id);
    }
    const id = window.setTimeout(warm, 2000);
    return () => window.clearTimeout(id);
  }, []);
  useEffect(() => {
    onScreen.current = { warehouseId, customerId, draftId, discount, notes, po, later, lines, payments };
  });
  useEffect(() => {
    if (!scopeUser) return;
    thawStash(); // a form opened after a sign-out keeps again (the sign-out froze the stash: nav N3 re-review N-1)
    const scope = { userId: scopeUser, branch: scopeBranch };
    const saleId = (ids.current.saleId ??= crypto.randomUUID());
    // the shell's branch changed under this form: the sale is still on screen here, so the copy just kept under the old branch goes
    if (keptUnder.current && keptUnder.current.branch !== scopeBranch) dropSale(window.sessionStorage, companyId, keptUnder.current, saleId);
    keptUnder.current = scope;
    const keep = () => {
      const id = ids.current.saleId ?? saleId; // a resumed sale brought its own
      if (posted.current) dropPosted(window.sessionStorage, companyId, scopeUser, id, posted.current);
      else if (onScreen.current) keepSale(window.sessionStorage, companyId, scope, { ...onScreen.current, saleId: id, requestId: ids.current.requestId, maybe: ids.current.maybe, version: version.current }, Date.now());
    };
    window.addEventListener("pagehide", keep);
    return () => {
      window.removeEventListener("pagehide", keep);
      keep();
    };
  }, [companyId, scopeUser, scopeBranch]);
  const kept = useSyncExternalStore(noSubscribe, () => (stashScope ? window.sessionStorage.getItem(stashKey(companyId, stashScope)) : null), () => null);
  const [openedAt] = useState(() => Date.now());
  const [stashSeen, setStashSeen] = useState(false);
  const offer = stashScope && !draft && !stashSeen && lines.length === 0 ? parseSale(kept, openedAt, stashScope.userId) : null;
  const taxMap = useMemo(() => Object.fromEntries(taxList.map((x) => [x.id, { rate: x.rate, inclusive: x.inclusive, active: x.active } satisfies TaxRef])), [taxList]);

  function newPayment(method: PaymentMethod, auto = false, cur: "SDG" | "USD" = currency): SalePayment {
    return { key: nextKey(), method, amount: "", auto, cashAccountId: boxesFor(method, boxes, branchId, cur)[0]?.id ?? "", reference: "", attachmentPath: null };
  }

  // C10 (nav N3): the warehouses live in the inventory area; «المخازن» for the owner, who can for the others
  if (warehouses.length === 0) return <Alert tone="warning" action={<FixLink fix={{ id: "warehouses" }} />}>{t("noWarehouse")}</Alert>;

  const figures = saleFigures(lines, { discount, taxes: taxMap });
  const total = serverTotal ?? figures.total;
  // dollars handed over (cash_usd) exist on a pound invoice only; a dollar invoice is paid in dollars by its own methods
  const plan = paymentPlan(payments, total, currency === "USD" ? null : usd);
  const amounts = plan.amounts;
  const left = plan.left;
  const hasUsd = payments.some((p) => p.method === "cash_usd");
  const itemName = (id: string) => lines.find((l) => l.itemId === id)?.name;
  const noPriceLine = lines.find((_, i) => figures.problems.line[i + 1] === "noPrice");

  /** Any edit makes the server's last answer stale: its marks go (the draft stays, to be saved again). An edit of the lines also drops the
   *  server's total: the form computes again from what is on screen (a payment edit keeps it). */
  function edited(linesToo = true) {
    setWarehouseId((p) => p ?? warehouseId);
    // «recorded as invoice N, press again for a new sale» stays: the next press does record one
    setErrors((x) => (elsewhere ? { ...NO_SALES_ERRORS, form: x.form } : NO_SALES_ERRORS));
    setProblem(null);
    setCredit(null);
    setCreditNeed(null);
    setBranchFix(false);
    setNeedCustomer(false);
    if (linesToo) setServerTotal(null);
  }

  /** An edit of the lines in the editor (pick, scan, quantity, remove): the server's last answer is stale, as for any edit. */
  function editLines(next: SetStateAction<SaleLine[]>) {
    edited();
    setLines(next);
  }

  /** The customer changed: his price list may differ, so every line is priced again from it (S21) and the user is told what changed. */
  function chooseCustomer(id: string, list: CustomerRow[] = allCustomers) {
    edited();
    setCustomerId(id); // the editor clears its search: the results on screen were priced from the last customer's list
    const chosen = list.find((c) => c.id === id);
    const nextCur = chosen?.currency ?? "SDG";
    const next = customerListId(chosen?.priceListId, priceLists) ?? undefined;
    // another currency (a dollar customer, nav round N1): the payments start again in that currency's boxes and methods
    if (nextCur !== currency) setPayments([newPayment("cash", true, nextCur)]);
    if ((next === listId && nextCur === currency) || lines.length === 0) return;
    void reprice(next, nextCur);
  }

  /** «أكمل ما كتبت»: the sale kept when the user left (N6): its warehouse and customer when they still exist, its lines and payments. */
  function resume(k: SaleStash) {
    if (stashScope) dropSale(window.sessionStorage, companyId, stashScope);
    setStashSeen(true);
    ids.current = { saleId: k.saleId, requestId: k.requestId, maybe: k.maybe };
    edited();
    if (warehouses.some((w) => w.id === k.warehouseId)) setWarehouseId(k.warehouseId);
    if (allCustomers.some((c) => c.id === k.customerId)) setCustomerId(k.customerId);
    setLines(k.lines.map((l) => ({ ...l, key: nextKey() })));
    if (k.payments.length > 0) setPayments(k.payments.map((p) => ({ ...p, key: nextKey() })));
    setDiscount(k.discount);
    setNotes(k.notes);
    setPo(k.po ?? "");
    setLater(k.later === true);
    version.current = k.version;
    setDraftId(k.draftId); // none too: under another sale's draft its own request id would not count
    if (k.maybe) setWarned(true);
  }

  /** «أضف عميلاً» (quick add): the new customer joins the list and is chosen for this invoice. */
  function customerAdded(c: CustomerRow, known?: boolean) {
    const list = [...allCustomers.filter((x) => x.id !== c.id), c];
    setAdded((a) => [...a.filter((x) => x.id !== c.id), c]);
    setQuickAdd(false);
    chooseCustomer(c.id, list);
    notify.success(tc(known ? "quick.chosen" : "quick.added", { name: c.name, doc: "invoice" }), { key: "added" });
  }

  /** Every line priced again from `list`. A failure marks every line (submit is blocked) and offers to try again (review I-1). */
  async function reprice(list: string | undefined, cur: "SDG" | "USD" = currency) {
    if (!branchId) return;
    setRepricing(true);
    setNotice(null);
    try {
      const found = new Map<string, LookupItem>();
      for (const code of repriceCodes(lines)) {
        const r = await fetchLookup(companyId, code, { branchId, listId: list });
        if (!r.ok) throw new Error("lookup");
        for (const it of r.data.items) found.set(it.id, it);
      }
      const { changed, apply } = repriceLines(lines, found, pricing(cur));
      // a line picked while the prices were read is priced already from the new list: left as it is (R1-m-2, the found.has guard in apply)
      setLines(apply);
      setRepriceFailed(false);
      setNotice(changed > 0 ? t("repriced", { count: changed }) : null);
    } catch {
      setLines(markRepriceFailed);
      setRepriceFailed(true);
    } finally {
      setRepricing(false);
    }
  }

  function chooseWarehouse(id: string) {
    edited();
    const nextBranch = warehouses.find((w) => w.id === id)?.branchId ?? null;
    setWarehouseId(id);
    // branch prices and stock belong to the warehouse's branch; a draft moved off its stopped warehouse inside its branch keeps its lines
    if (!stopped || nextBranch !== branchId) setLines([]);
    setPayments((ps) => rebox(ps, boxes, nextBranch, currency)); // a box of the old branch is refused (cash_account_branch)
  }

  function setPayment(key: string, patch: Partial<SalePayment>) {
    edited(false);
    setPayments((ps) => {
      const next = ps.map((p) => {
        if (p.key !== key) return p;
        const n = { ...p, ...patch };
        if (patch.method && patch.method !== p.method) {
          n.cashAccountId = boxesFor(patch.method, boxes, branchId, currency)[0]?.id ?? "";
          // dollars are typed as dollars, never the auto-filled pound remainder (review C-1)
          if (patch.method === "cash_usd") { n.auto = false; n.amount = ""; }
        }
        return n;
      });
      // the auto payment became dollars: the first pound payment takes its place
      if (!next.some((p) => p.auto)) {
        const first = next.findIndex((p) => p.method !== "cash_usd" && p.method !== "credit");
        if (first >= 0 && ps.find((p) => p.key === key)?.auto) next[first] = { ...next[first], auto: true };
      }
      return next;
    });
  }

  async function attach(key: string, file: File) {
    setUploadError(null);
    const problem = attachmentProblem(file);
    if (problem === "size") return setUploadError(t("attachmentTooBig"));
    if (problem) return setUploadError(t("attachmentFailed"));
    setUploading(key);
    const fd = new FormData();
    fd.set("companyId", companyId);
    fd.set("file", file);
    try {
      const res = await uploadPaymentAttachmentAction(fd);
      if (res.ok) setPayment(key, { attachmentPath: res.data.path });
      else setUploadError(t("attachmentFailed"));
    } catch {
      setUploadError(t("attachmentFailed"));
    } finally {
      setUploading(null);
    }
  }

  /** The answer of a save-and-post or of a post with approvals: success = the invoice page (with its warnings); else say why, keep the draft. */
  function settle(res: ActionResult<Saved> | undefined, sent: string[]): boolean {
    if (res?.ok) {
      tokens.current = {};
      posted.current = res.data.id;
      if (scopeUser && ids.current.saleId) dropPosted(window.sessionStorage, companyId, scopeUser, ids.current.saleId, res.data.id);
      created(); // the invoice exists: «فاتورة جديدة» opens empty next time (its lines, payments and lock were kept: T7-F)
      const doc = { id: res.data.id, label: res.data.number ?? ti("saved"), href: carryBranch(`/${companyId}/sales/invoices/${res.data.id}`, window.location.search) };
      if (res.data.replayed) notify.warning(ti("savedAgain", { number: res.data.number ?? "" }), doc, { op: "again" });
      else notify.success(ti("saved"), { doc });
      notify.warnings(res.warnings.map((w) => salesWarningMessage(ts, w.code)), doc, { op: "sale" });
      router.push(doc.href);
      return true;
    }
    if (!res) {
      setErrors(NO_SALES_ERRORS); // the request failed: form.error says why (offline, or a page older than the server: reload)
      return false;
    }
    const d = (res.detail ?? {}) as { draftId?: string; context?: SaleApprovalNeed["context"]; errors?: Parameters<typeof applyListPrices>[1];
      status?: string; by?: string; id?: string; same?: boolean };
    version.current = nextVersion(res, draftId, version.current);
    const was = recordedIn(res);
    if (was?.status === "colleague") {
      // a colleague changed this draft since it was opened, or since a lost press left it: said with its link; the next press puts what is here in its place
      setDraftId(was.id);
      setElsewhere(was.id);
      setErrors({ ...NO_SALES_ERRORS, form: te("recorded.colleague", { label: was.label ?? "none" }) });
      return false;
    }
    if (typeof d.draftId === "string") {
      setDraftId(d.draftId);
      if (res.code !== "DOCUMENT_NOT_DRAFT") setMarkSaved(true); // the refusal kept the sale as a draft: the screen as it stands is saved
    }
    // R1-I-1: the draft was posted by another user (or changed by one before this post): never a success, show which invoice
    if (res.code === "DOCUMENT_NOT_DRAFT" && d.status === "posted" && typeof d.id === "string") {
      setElsewhere(d.id);
      setTheirs(d.by === "other" && d.same !== false);
    }
    // cancelled elsewhere: the id goes, the form's content stays, the next press saves a new draft
    if (res.code === "DOCUMENT_NOT_DRAFT" && d.status === "cancelled") {
      setDraftId(null);
      ids.current.requestId = null;
    }
    // the draft is an invoice of other content: what is here was not recorded, and the next press is a sale of its own. Another user's with THIS
    // content is this sale: the ids stay, so that a second press is refused again and never records the same goods twice
    if (res.code === "DOCUMENT_NOT_DRAFT" && d.status === "posted" && (d.by === "changed" || (d.by === "other" && d.same === false))) {
      setDraftId(null);
      ids.current = { ...ids.current, requestId: null, maybe: true };
    }
    // an earlier send whose answer was lost did reach the server, and the sale was changed since: said before anything else is recorded
    if (requestConflict(res)) {
      ids.current = { ...ids.current, requestId: null, maybe: true };
      setErrors(NO_SALES_ERRORS);
      setWarned(true);
      return false;
    }
    const mapped = salesErrorsOf(ts, te, res, { shown: SHOWN, itemName, currency });
    // the banner's and the payments' sentences carry their fix (a closed period, a missing box, an inactive tax…: nav N3)
    setSentPayments(sent);
    if (res.code === "CREDIT_LIMIT_EXCEEDED") {
      const r = creditRefusal(d as Parameters<typeof creditRefusal>[0]);
      setCredit({ ...r, payPart: payPartHelps(r, (d as { overdue?: unknown }).overdue === true) });
    }
    const fieldErrs = (d.errors ?? []) as { field?: string; code?: string }[];
    if (fieldErrs.some((x) => x.field === "customer_id" && x.code === "branch_not_allowed")) setBranchFix(true);
    // the server's «credit needs a named customer» (payments/credit_cash_customer): the same «أضف عميلاً» as the form's own check (M11)
    if (fieldErrs.some((x) => x.field === "payments" && x.code === "credit_cash_customer")) setNeedCustomer(true);
    if (res.code === "APPROVAL_REQUIRED" && d.context?.type === "sales_invoice") setNeed({ kind: "discount", minPrice: Array.isArray((d as { min_price_lines?: unknown }).min_price_lines), context: d.context, why: mapped.form ?? "" });
    // a credit refusal: collect, raise the limit, pay part now, or «اطلب موافقة مشرف» (the dialog then opens: nav N1 re-review N5)
    if (res.code === "CREDIT_LIMIT_EXCEEDED" && d.context?.type === "sales_invoice") setCreditNeed({ kind: "credit", context: d.context, why: mapped.form ?? "" });
    // a price the list no longer has (the dollar rate moved, the list changed): take the server's list price and let the user look again
    const repriced = applyListPrices(lines, d.errors ?? []);
    if (repriced.changed > 0) {
      setLines(repriced.lines);
      setNotice(t("listPricesApplied", { count: repriced.changed }));
    }
    const errs = d.errors ?? [];
    // the dollar rate moved (or is gone) since the form valued the dollars: the new rate, the user looks at the change again (C-1)
    const rateErr = errs.find((x) => x.field === "exchange_rate") as { code?: string; rate?: number } | undefined;
    if (rateErr?.code === "changed" && typeof rateErr.rate === "number") setUsd((u) => ({ rate: String(rateErr.rate), step: u?.step ?? null }));
    if (rateErr?.code === "missing") setUsd(null);
    // the server computed another total (a tax or a price changed while the form was open): refresh, show it, pay it on the same draft (I-3)
    // (only when the server's total is not the form's: a dollar tender that falls short is a payment problem, not a new total, R1-m-3)
    const totalErr = errs.find((x) => (x.field === "total" && x.code === "changed") || (x.field === "payments" && x.code === "sum_mismatch" && x.line === undefined)) as { code?: string; total?: number; paid?: number } | undefined;
    if (typeof totalErr?.total === "number" && !sameAmount(String(totalErr.total), total)) {
      void refreshTotals(String(totalErr.total), (res.detail as { lines?: { line: number; tax_id: string | null }[] }).lines);
    } else if (totalErr?.code === "sum_mismatch" && hasUsd) {
      setErrors({ ...mapped, form: t("usdShort", { paid: money(String(totalErr.paid ?? 0)), total: money(String(totalErr.total ?? 0)) }) });
      return false;
    }
    // the approval's dialog opens with the reason in it: the form says it once the dialog is closed without an approval, not behind it too
    setErrors(res.code === "APPROVAL_REQUIRED" && d.context?.type === "sales_invoice" ? { ...mapped, form: null } : mapped);
    return false;
  }

  /** After the server computed another total: re-read the taxes and the dollar rate, take the lines' taxes from the save, and show the
   *  server's total, which the payments now cover; the user adjusts them and confirms again on the same draft (review I-3). */
  async function refreshTotals(server: string, lineTaxes: { line: number; tax_id: string | null }[] | undefined) {
    const refs = await saleRefsAction({ companyId }).catch(() => undefined);
    if (refs?.ok) {
      setTaxList(refs.data.taxes);
      setUsd(refs.data.usd);
    }
    if (lineTaxes) setLines((ls) => ls.map((l, i) => {
      const x = lineTaxes.find((y) => y.line === i + 1);
      return x ? { ...l, taxId: x.tax_id } : l;
    }));
    setServerTotal(server);
    setNotice(t("totalChanged", { total: fmt(server) }));
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (inFlight.current || repricing) return; // a double click: the first press is already on its way; or prices still being read
    setProblem(null);
    setNeedCustomer(false);
    setCredit(null);
    setCreditNeed(null);
    setBranchFix(false);
    setNotice(null);
    setReopened(false);
    setElsewhere(null);
    setTheirs(false);
    setWarned(false);
    if (!warehouses.some((w) => w.id === warehouseId)) return setErrors({ ...NO_SALES_ERRORS, fields: { warehouse_id: at.chooseWarehouse } });
    if (lines.length === 0) return setProblem(t("needLines"));
    if (Object.keys(figures.problems.line).length > 0) return setProblem(t("fixLines"));
    if (figures.problems.discount) return setProblem(ts(`discount.${figures.problems.discount}`));
    if (payments.some((p) => p.method === "credit") && (!customer || customer.isCash)) {
      setNeedCustomer(true);
      return setProblem(t("creditNeedsCustomer"));
    }
    if (plan.problem) return setProblem(t(`usdProblem.${plan.problem}`));
    // the save takes at most 2 decimals on a payment (payments/amount_invalid)
    if (payments.some((p, i) => !p.auto && (amounts[i].split(".")[1]?.length ?? 0) > 2)) return setProblem(t("amountDecimals"));
    if (!isZeroAmount(left)) return setProblem(t("sumMismatch"));
    const kept = payments.map((p, i) => ({ p, amount: amounts[i] })).filter((x) => Number(x.amount) > 0);
    const body = {
      companyId, warehouseId, customerId: customerId || undefined, currency, notes: notes.trim() || undefined, customerPoNumber: po.trim() || undefined, discount: discount.trim() || undefined,
      draftId: draftId ?? undefined, version: draftId ? version.current : undefined, expectedTotal: total, ...(hasUsd && usd ? { usdRate: usd.rate } : {}),
      ...(later ? { deliveryMode: "later" as const } : {}),
      lines: lines.map((l) => ({ itemId: l.itemId, itemUnitId: l.itemUnitId, qty: l.qty, unitPrice: l.price ?? "", ...(l.warehouseId ? { warehouseId: l.warehouseId } : {}) })),
      payments: kept.map(({ p, amount }) => ({
        method: p.method, amount,
        ...(p.method !== "credit" && p.cashAccountId ? { cashAccountId: p.cashAccountId } : {}),
        ...(p.method === "bank" && p.reference.trim() ? { reference: p.reference.trim() } : {}),
        ...(p.method === "bank" && p.attachmentPath ? { attachmentPath: p.attachmentPath } : {}),
      })),
    };
    inFlight.current = true;
    setLocked(true);
    tokens.current = {}; // a new save makes a new version of the draft: an earlier approval no longer fits it
    try {
      const res = await form.submit({ ...body, requestId: (ids.current.requestId ??= crypto.randomUUID()) });
      if (settle(res, kept.map((x) => x.p.key))) return; // keep the button blocked while the page changes
    } catch {
      setErrors({ ...NO_SALES_ERRORS, form: te("network") });
    }
    inFlight.current = false;
    setLocked(false);
  }

  /** The PIN dialog gave a token: post the SAME draft with every token gathered so far (a discount and a credit may both be needed). */
  async function postApproved(token: string): Promise<string | null> {
    if (!need || !draftId) return te("UNKNOWN");
    tokens.current = { ...tokens.current, [need.kind === "credit" ? "credit_token" : "discount_token"]: token };
    inFlight.current = true;
    setLocked(true);
    try {
      let stale = false;
      const res = await cash.ask(postSaleDraftAction)({ companyId, invoiceId: draftId, approval: tokens.current, ...(hasUsd && usd ? { usdRate: usd.rate } : {}) }).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
      if (res?.ok) {
        setNeed(null);
        settle(res, sentPayments);
        return null;
      }
      inFlight.current = false;
      setLocked(false);
      if (!res) return te(stale ? "staleVersion" : "network");
      if (res.code === "INVALID_APPROVER") tokens.current = {};
      if (res.code === "DOCUMENT_NOT_DRAFT" || (res.code === "VALIDATION_FAILED" && ((res.detail as { errors?: { field?: string }[] })?.errors ?? []).some((x) => x.field === "exchange_rate"))) {
        setNeed(null); // posted or cancelled elsewhere, or the dollar rate moved: said on the form, not in the PIN dialog
        settle(res, sentPayments);
        return null;
      }
      const next = (res.code === "APPROVAL_REQUIRED" || res.code === "CREDIT_LIMIT_EXCEEDED") ? (res.code === "CREDIT_LIMIT_EXCEEDED" ? "credit" : "discount") : null;
      if (next && next !== need.kind) {
        setNeed(null); // the other need: its own dialog, its own approver list
        settle(res, sentPayments);
        return null;
      }
      return salesErrorsOf(ts, te, res, { shown: SHOWN, itemName, currency }).form;
    } catch {
      inFlight.current = false;
      setLocked(false);
      return te("network");
    }
  }

  async function discardDraft() {
    if (!draftId) return;
    const res = await cancelSaleDraftAction({ companyId, invoiceId: draftId }).catch(() => undefined);
    // his own cancel, whose answer was lost: done
    const mine = cancelLost.current === draftId && !!res && !res.ok && res.code === "DOCUMENT_NOT_DRAFT";
    cancelLost.current = !res || (!res.ok && res.code === "UNKNOWN") ? draftId : null;
    if (res?.ok || mine) {
      setDraftId(null);
      setSavedSig(null);
      ids.current.requestId = null;
      setNotice(null);
      setReopened(false);
      notify.success(t("draftDiscarded"));
    } else if (res?.code === "DOCUMENT_NOT_DRAFT") {
      // cancelled already (its only answer: sales_invoice_cancel): nothing of it stands, so nothing «may be recorded»
      setDraftId(null);
      ids.current.requestId = null;
      setErrors({ ...NO_SALES_ERRORS, form: ts("code.draftCancelled") });
    } else if (res?.code === "VALIDATION_FAILED") {
      // posted by an earlier press whose answer was lost (a posted invoice needs a reason): said until he presses, whatever he edits
      // The request id STAYS (T007c round 6): if its first send made that invoice, the next press is answered by it: «recorded before» for the
      // same content, else «changed» with its number, and only the press after that is a new sale. A new id here would record at once.
      setDraftId(null);
      ids.current = { ...ids.current, maybe: true };
      setErrors(NO_SALES_ERRORS);
      setWarned(true);
    } else setErrors({ ...NO_SALES_ERRORS, form: res ? salesErrorsOf(ts, te, res, { currency }).form : te("network") });
  }

  /** A colleague recorded this sale: it is done, so the copy kept of it goes with the form. */
  function startNew() {
    posted.current = elsewhere;
    onAnother();
  }

  const pending = form.pending || locked;
  const branchWarehouses = warehouses.filter((w) => w.branchId === branchId);
  // the sale as its draft holds it (a refusal saved it, or it was reopened): leaving then loses nothing, so a fix link of the refusal
  // («استلم مخزوناً»…) is not asked about (CI e2e fix-links:26); an edit after that is unsaved again
  const screenSig = JSON.stringify([warehouseId, customerId, discount, notes, po, later, lines, payments]);
  if (markSaved) {
    setMarkSaved(false);
    setSavedSig(screenSig);
  }
  const paymentError = (key: string) => {
    const n = sentPayments.indexOf(key);
    return n >= 0 ? errors.payments[n + 1] : undefined;
  };
  // the lines read-only, while the editor's code loads (and in the server HTML) or under «أعد المحاولة» after a failed download
  const linesReadOnly = lines.length === 0 ? <Text variant="meta">{t("noLines")}</Text> : (
    <DataTable label={t("linesLabel")} rows={lines} rowKey={(l) => l.key} columns={[
      { key: "item", header: t("item"), kind: "name", cell: (l) => <bdi>{l.name} — {l.unitName}</bdi> },
      { key: "qty", header: t("qty"), kind: "num", cell: (l) => <bdi dir="ltr">{l.qty}</bdi> },
      { key: "price", header: t("price"), kind: "num", cell: (l) => (l.price === null ? "—" : <bdi dir="ltr">{fmt(l.price)}</bdi>) },
    ]} />
  );

  // a credit refusal (limit or overdue): collect from the customer, or raise his limit, and come back to this same draft (principle 2)
  const back = hrefWithBranch(draftId ? `/${companyId}/sales/new?draft=${draftId}` : customer && !customer.isCash ? `/${companyId}/sales/new?customer=${customer.id}` : `/${companyId}/sales/new`,
    scopeBranch === "all" ? null : scopeBranch);
  const creditActions = credit && customer && !customer.isCash ? (
    <CreditFix companyId={companyId} customerId={customer.id} back={back} credit={credit} canCollect={canCollect} canManageCustomers={canManageCustomers}
      onApproval={creditNeed && branchId ? () => setNeed(creditNeed) : undefined}
      onPayPart={credit.room !== null && payments.some((p) => p.method === "credit") ? () => {
        const room = credit.room as string;
        edited(false);
        setPayments((ps) => payPartNow(ps, room, () => newPayment("cash", true)));
      } : undefined} />
  ) : undefined;
  // a dollar customer (review M8): the post needs today's dollar rate even for dollar-priced items, and cash or bank needs a dollar box
  const usdBoxes = currency === "USD" ? boxes.filter((b) => b.currency === "USD" && b.branchId === branchId) : [];
  const usdNoRateNow = currency === "USD" && !usd;
  const usdNoBox = !!branchId && currency === "USD" && usdBoxes.length === 0;

  const toPosted = <Button variant="ghost" href={hrefWithBranch(`/${companyId}/sales/invoices/${elsewhere}`, scopeBranch === "all" ? null : scopeBranch)}>{t("openPosted")}</Button>;

  return (
    // every fix link of this form comes back to this sale: its saved draft once a refusal left one, so its lines return (review N3 I-3)
    <FixBack.Provider value={back}>
    <Form onSubmit={submit} gap="lg">
      <LeaveGuard when={(lines.length > 0 || notes.trim() !== "") && hasEdits(screenSig, savedSig ?? "", pending)} messages={ui.leave} />
      {offer ? (
        <Alert tone="info" action={<>
          <Button type="button" variant="ghost" onClick={() => resume(offer)}>{t("stash.resume")}</Button>
          <Button type="button" variant="ghost" onClick={() => { if (stashScope) dropSale(window.sessionStorage, companyId, stashScope); setStashSeen(true); }}>{t("stash.discard")}</Button>
        </>}>{t("stash.found", { count: offer.lines.length })}</Alert>
      ) : null}
      <ErrorAlert error={problem} action={needCustomer && canManageCustomers ? <Button type="button" variant="ghost" icon="plus" onClick={() => setQuickAdd(true)}>{t("addCustomer")}</Button>
          : plan.problem === "noRate" && problem === t("usdProblem.noRate") ? <FixLink fix={{ id: "rate" }} /> : undefined} />
      <ErrorAlert error={form.requestFailed && form.error ? form.error : null} />
      {warned ? <WarningAlert action={<Button variant="ghost" href={`/${companyId}/sales/invoices`}>{t("openList")}</Button>}>{t("maybeRecorded")}</WarningAlert> : null}{/* branch-free: he looks for one sale, whatever its branch */}
      <ErrorAlert error={errors.form} action={elsewhere ? (theirs ? <>{toPosted}<Button type="button" variant="ghost" onClick={startNew}>{te("recorded.startNew")}</Button></> : toPosted)
          : creditActions ?? <FixLink refusal={errors.refusal} />} />
      {reopened ? <Alert tone="info">{t("draftReopened")}</Alert> : null}
      {notice ? <Alert tone="warning">{notice}</Alert> : null}
      {usd && lines.some((l) => l.priceIssue === "noRate") && !repricing ? (
        <Alert tone="info" action={<Button type="button" variant="ghost" onClick={() => void reprice(listId)}>{t("repriceNow")}</Button>}>{t("rateArrived")}</Alert>
      ) : null}
      <ErrorAlert error={repriceFailed ? t("repriceFailed") : null} action={<Button type="button" variant="ghost" disabled={repricing} onClick={() => void reprice(listId)}>{t("repriceRetry")}</Button>} />
      {stopped ? <Alert tone="warning" action={<FixLink fix={{ id: "warehouseStopped" }} />}>{t("warehouseStopped", { name: stopped.name })}</Alert> : null}
      {draftId ? (
        <Alert tone="warning" action={canCancelDraft ? <Button type="button" variant="ghost" disabled={pending} onClick={() => void discardDraft()}>{t("discardDraft")}</Button> : undefined}>
          {t("draftKept")}
        </Alert>
      ) : null}
      <Card>
        <Stack>
          <Row>
            <SearchSelect label={t("warehouse")} messages={ui.select} value={warehouseId} onChange={chooseWarehouse} error={errors.fields.warehouse_id}
              placeholder={at.chooseWarehouse} hint={at.warehouseHint(warehouseId, warehouses)}
              onSame={() => edited(false)} options={stopped ? [{ value: stopped.id, label: t("stoppedOption", { name: stopped.name }), disabled: true }, ...warehouseChoices] : warehouseChoices} />
            <SearchSelect label={t("customer")} messages={ui.select} value={customerId} onChange={(v) => { void chooseCustomer(v); }}
              error={errors.fields.customer_id} disabled={repricing} options={customerChoices} />
            <Select label={t("delivery")} value={later ? "later" : "immediate"} hint={t(later ? "deliveryHint.later" : "deliveryHint.immediate")} onChange={(e) => { edited(false); setLater(e.target.value === "later"); }}
              options={(["immediate", "later"] as const).map((m) => ({ value: m, label: t(`deliveryModes.${m}`) }))} />
          </Row>
          {canManageCustomers ? (
            <Row><Button type="button" variant="ghost" icon="plus" disabled={repricing || pending} onClick={() => setQuickAdd(true)}>{t("addCustomer")}</Button></Row>
          ) : null}
          {currency === "USD" ? <Text variant="meta" testId="sale-usd-invoice">{t("usdInvoice")}</Text> : null}
          {customer && (usdNoRateNow || usdNoBox || (branchFix && !customer.isCash)) ? (
            <Stack>
              {([usdNoRateNow ? "usdRate" : null, usdNoBox ? "usdBox" : null, branchFix && !customer.isCash ? "branches" : null] as const)
                .filter((n): n is "usdRate" | "usdBox" | "branches" => n !== null).map((need) => (
                  <CustomerSetupFix key={need} companyId={companyId} customerId={customer.id} back={back} need={need}
                    canRates={canRates} canAccounts={canAccounts} canManageCustomers={canManageCustomers} />
                ))}
            </Stack>
          ) : null}
          {repricing ? <Text variant="meta">{t("repricing")}</Text> : null}
          {/* what the marked lines need, with the page that gives it (C12, C19, C20: nav N3) */}
          {!usd && lines.some((l) => l.priceIssue === "noRate") ? (
            <Alert tone="warning" action={<FixLink fix={{ id: "rate" }} />}>{t("linesNeedRate")}</Alert>
          ) : null}
          {noPriceLine ? (
            <Alert tone="warning" action={<FixLink fix={{ id: "itemPrice", recordId: noPriceLine.itemId }} />}>{t("lineNeedsPrice", { item: noPriceLine.name })}</Alert>
          ) : null}
          {Object.values(figures.problems.line).includes("taxInactive") ? (
            <Alert tone="warning" action={<FixLink fix={{ id: "taxes" }} />}>{t("lineProblem.taxInactive")}</Alert>
          ) : null}
          <SaleLinesEditor fallback={linesReadOnly} companyId={companyId} lines={lines} onChange={editLines} currency={currency} priceListId={listId ?? null}
            usdRate={usd?.rate ?? null} taxes={taxMap} canOverridePrice={false} warehouseId={warehouseId} lineWarehouses={branchWarehouses} errors={lineErrorsByKey(lines, errors.lines)}
            branchId={branchId} disabled={!warehouseId} customerId={customerId} discount={discount} total={total} />
          <Row>
            <TextInput label={t("discount")} hint={t("discountHint")} inputMode="decimal" dir="ltr" autoComplete="off" value={discount}
              onChange={(e) => { edited(); setDiscount(e.target.value); }}
              error={errors.fields.discount ?? (figures.problems.discount ? ts(`discount.${figures.problems.discount}`) : undefined)} />
          </Row>
          {figures.discountTotal !== "0.00" || figures.taxTotal !== "0.00" ? (
            <Text variant="meta" testId="sale-breakdown">
              {t("breakdown", { subtotal: fmt(figures.subtotal), discount: fmt(figures.discountTotal), tax: fmt(figures.taxTotal) })}
            </Text>
          ) : null}
          <KpiCard label={t("total")} value={fmt(total)} testId="sale-total-figure" />
          {serverTotal !== null && serverTotal !== figures.total ? <Text variant="meta">{t("serverTotalNote", { form: fmt(figures.total) })}</Text> : null}
        </Stack>
      </Card>

      <Card>
        <Stack>
          <Heading>{t("paymentsTitle")}</Heading>
          <ErrorAlert error={uploadError} />
          <FieldError action={<FixLink refusal={errors.refusal} />}>{errors.fields.payments}</FieldError>
          {!usd && currency === "SDG" ? <Row><Text variant="meta">{t("usdNoRate")}</Text><FixLink fix={{ id: "rate" }} /></Row> : null}
          {payments.map((p, i) => {
            const options = boxesFor(p.method, boxes, branchId, currency);
            // dollars handed over: a pound invoice only, with a rate, and one dollar row per invoice (the server's rules)
            const methods = METHODS.filter((m) => m !== "cash_usd" || (currency === "SDG" && (p.method === "cash_usd" || (usd && !payments.some((x) => x.key !== p.key && x.method === "cash_usd")))));
            return (
              <Stack key={p.key}>
                <Row>
                  <Select label={t("method")} value={p.method} onChange={(e) => setPayment(p.key, { method: e.target.value as PaymentMethod })}
                    options={methods.map((m) => ({ value: m, label: tm(m) }))} />
                  <TextInput label={`${t("amount")}${p.method === "cash_usd" || currency === "USD" ? " (USD)" : ""}`} inputMode="decimal" dir="ltr" autoComplete="off"
                    value={amounts[i]} onChange={(e) => setPayment(p.key, { amount: e.target.value, auto: false })} error={paymentError(p.key)}
                    hint={p.method === "cash_usd" && usd && plan.usdValue ? t("usdValue", { value: money(plan.usdValue), rate: usd.rate.replace(/\.?0+$/, "") }) : undefined} />
                  {p.method !== "credit" ? (
                    <SearchSelect label={t("box")} messages={ui.select} value={p.cashAccountId} onChange={(v) => setPayment(p.key, { cashAccountId: v })}
                      options={options.map((b) => ({ value: b.id, label: b.name }))} hint={branchId && options.length === 0 ? t("noBoxForMethod") : undefined} />
                  ) : null}
                </Row>
                {branchId && p.method !== "credit" && options.length === 0 ? <FixLink fix={{ id: "cash" }} /> : null}
                {p.method === "bank" ? (
                  <Row>
                    <TextInput label={t("reference")} dir="ltr" autoComplete="off" maxLength={120} value={p.reference}
                      onChange={(e) => setPayment(p.key, { reference: e.target.value })} />
                    <FileInput messages={ui.file} label={t("attachment")} buttonLabel={t("attachmentButton")} accept={ATTACHMENT_TYPES.join(",")}
                      loadingHint={t("attachmentUploading")} disabled={uploading !== null}
                      statusText={uploading === p.key ? t("attachmentUploading") : p.attachmentPath ? t("attachmentDone") : ""}
                      onFile={(f) => void attach(p.key, f)} />
                  </Row>
                ) : null}
                {payments.length > 1 ? (
                  <Button variant="ghost" type="button" onClick={() => { edited(); setPayments((ps) => {
                    const rest = ps.filter((x) => x.key !== p.key);
                    return rest.some((x) => x.auto) ? rest : rest.map((x, j) => (j === 0 ? { ...x, auto: true } : x));
                  }); }}>{t("removePayment")}</Button>
                ) : null}
              </Stack>
            );
          })}
          <Button type="button" onClick={() => { edited(); setPayments((ps) => [...ps, newPayment("bank")]); }}>{t("addPayment")}</Button>
          <Text testId="sale-remaining">{isZeroAmount(left) ? t("paidAll") : t("remaining", { amount: fmt(left) })}</Text>
          {!isZeroAmount(plan.change) ? <Text testId="sale-change">{t("changeDue", { amount: money(plan.change) })}</Text> : null}
          {plan.problem ? <Alert tone="warning" action={plan.problem === "noRate" ? <FixLink fix={{ id: "rate" }} /> : undefined}>{t(`usdProblem.${plan.problem}`)}</Alert> : null}
          <TextInput label={t("customerPoField")} maxLength={60} dir="auto" autoComplete="off" value={po} onChange={(e) => { edited(); setPo(e.target.value); }} error={errors.fields.customer_po_number} />
          <TextInput label={t("notes")} maxLength={400} value={notes} onChange={(e) => { edited(); setNotes(e.target.value); }} />
        </Stack>
      </Card>

      <Button variant="primary" type="submit" block pending={pending} disabled={repricing} pendingLabel={t("submitting")}>{t("submit")}</Button>
      {branchId && need ? (
        <SaleApproval need={need} companyId={companyId} branchId={branchId} onToken={postApproved}
          onClose={() => { if (need?.kind === "discount") setErrors((e) => ({ ...e, form: need.why })); setNeed(null); }} />
      ) : null}
    </Form>
    {cash.dialog}
    {canManageCustomers && quickAdd ? <CustomerQuickAdd companyId={companyId} once={addOnce} doc="invoice" open onClose={() => setQuickAdd(false)} onAdded={customerAdded} defaultType={defaultCustomerType} /> : null}
    </FixBack.Provider>
  );
}

/** SaleForm that opens empty on the next visit after a successful create (FreshForm, T007 T7-F). A refused or failed save keeps the sale on screen; a draft reopened by ?draft= is keyed by the page. */
export function SaleForm(props: Omit<Parameters<typeof SaleFormBody>[0], "onAnother">) {
  const [again, another] = useStartOver(!!props.draft);
  return <FreshForm key={again}><SaleFormBody {...props} onAnother={another} /></FreshForm>;
}
