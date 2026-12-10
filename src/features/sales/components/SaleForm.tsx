"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { FileInput } from "@/components/ui/FileInput";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { hasEdits } from "@/components/ui/leave-guard-model";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { LineItemsGrid } from "@/components/ui/LineItemsGrid";
import { KpiCard } from "@/components/ui/KpiCard";
import { CellInput, Select, TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { useItemSearch } from "@/features/inventory/components/stock/doc-client";
import { fetchLookup } from "@/features/inventory/components/lookup-client";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { isRequestConflict, useRequestId } from "@/lib/hooks/useRequestId";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { LookupItem } from "@/types/inventory";
import type { CashBoxRef, CustomerRow, PaymentMethod, SaleDraft, SalePriceList, SaleTax, WarehouseRef } from "@/types/sales";
import { cancelSaleDraftAction, confirmSaleAction, postSaleDraftAction, saleRefsAction, uploadPaymentAttachmentAction } from "../actions";
import { ATTACHMENT_TYPES, attachmentProblem } from "../attachment";
import { money } from "./format";
import { parseUnits } from "@/lib/money/decimal-text";
import type { SaleApprovalNeed } from "./SaleApproval";
import {
  addLine, applyListPrices, boxesFor, creditRefusal, customerListId, isZeroAmount, payPartHelps, payPartNow, paymentPlan, rebox, saleFigures, unitPrice,
} from "./sale-model";
import type { SaleLine, SalePayment, TaxRef, UsdTender } from "./sale-model";
import { NO_SALES_ERRORS, salesErrorsOf } from "./sales-errors";
import { dropSale, keepSale, parseSale, stashKey } from "./sale-stash";
import { thawStash } from "./sale-stash-drop";
import type { SaleStash, StashScope } from "./sale-stash";
import { FixBack } from "@/lib/nav/fix-scope";
import { lazyRetry } from "@/components/ui/lazy-retry";

import type { SalesErrors } from "./sales-errors";

const METHODS: PaymentMethod[] = ["cash", "bank", "credit", "cash_usd"];
// «أضف عميلاً» opens rarely: its dialog is loaded on the first click, not with the form (review M12, bundle margin)
const CustomerQuickAdd = lazyRetry(() => import("./CustomerQuickAdd").then((m) => m.CustomerQuickAdd));
// the "fix it there" links of a refusal or a missing prerequisite: loaded only when one is shown (same reason)
// the manager's PIN dialog opens only on a refusal that needs an approval: mounted (and loaded) only then
// a part that fails to download says so in its place with «أعد المحاولة»; the form keeps its lines (nav N1 review N1, lazyRetry)
const SaleApproval = lazyRetry(() => import("./SaleApproval").then((m) => m.SaleApproval));
const CreditFix = lazyRetry(() => import("./SaleFixLinks").then((m) => m.CreditFix));
const CustomerSetupFix = lazyRetry(() => import("./SaleFixLinks").then((m) => m.CustomerSetupFix));
const sameAmount = (a: string, b: string) => parseUnits(a, 4) === parseUnits(b, 4);
/** The fields this form marks itself; any other refusal is said in the banner. */
const SHOWN = ["discount", "customer_id", "warehouse_id", "payments"] as const;
let seq = 0;
const nextKey = () => `k${++seq}`;
const noSubscribe = () => () => {};
type Tokens = { discount_token?: string; credit_token?: string };
type Saved = { id: string; number: string | null };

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
export function SaleForm({ companyId, warehouses, customers, boxes, taxes, priceLists, usd: usdAtLoad, draft, initialWarehouseId, canCancelDraft, canManageCustomers = false, canCollect = false, canRates = false, canAccounts = false, initialCustomerId, stashScope = null }: {
  companyId: string; warehouses: WarehouseRef[]; customers: CustomerRow[]; boxes: CashBoxRef[]; taxes: SaleTax[]; priceLists: SalePriceList[];
  /** the dollar rate in force and the rounding step (null = no rate: the dollar method is not offered) */
  usd: UsdTender | null;
  /** a draft reopened from the list (I-2): the form continues it (its id is saved again) */
  draft?: SaleDraft | null;
  /** the warehouse a new invoice starts in (R42/O36: the current branch's sales warehouse; with «all branches» the main branch's) */
  initialWarehouseId: string;
  /** sales.invoice.cancel: may cancel the draft a refused sale left */
  canCancelDraft: boolean;
  /** sales.customers.manage: «أضف عميلاً» next to the customer, and «عدّل حد الائتمان» on a credit refusal (nav round N1) */
  canManageCustomers?: boolean;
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
}) {
  const t = useTranslations("sales.sale");
  const tm = useTranslations("sales.methods");
  const ts = useTranslations("sales.errors");
  const tc = useTranslations("sales.customers");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const router = useRouter();
  const form = useActionForm(confirmSaleAction);
  const requestIds = useRequestId();
  const inFlight = useRef(false);
  const [locked, setLocked] = useState(false);
  const pickerInput = useRef<HTMLInputElement>(null);
  // every active customer the member sees, dollar customers too: their invoice is in dollars (A11, nav round N1); plus the ones added here
  const [added, setAdded] = useState<CustomerRow[]>([]);
  const allCustomers = [...customers, ...added.filter((a) => !customers.some((c) => c.id === a.id))];
  const [quickAdd, setQuickAdd] = useState(false);
  /**
   * a credit refusal: what the banner offers (nav round N1, review I1): «حصّل من العميل» only when he owes or is overdue (creditRefusal),
   * «عدّل حد الائتمان» for holders, «ادفع الباقي الآن» when this sale alone is above the limit
   */
  const [credit, setCredit] = useState<(ReturnType<typeof creditRefusal> & { payPart: boolean }) | null>(null);
  /** the server's customer_id/branch_not_allowed: «افتح فروع العميل» for holders */
  const [branchFix, setBranchFix] = useState(false);
  /** the quick-add's «أُضيف العميل…»: its own line, so a repricing notice does not replace it (review M5) */
  const [addedNotice, setAddedNotice] = useState<string | null>(null);
  const [needCustomer, setNeedCustomer] = useState(false);
  const startWarehouse = draft && warehouses.some((w) => w.id === draft.warehouseId) ? draft.warehouseId : initialWarehouseId;
  const [warehouseId, setWarehouseId] = useState(warehouses.some((w) => w.id === startWarehouse) ? startWarehouse : warehouses[0]?.id ?? "");
  const branchId = warehouses.find((w) => w.id === warehouseId)?.branchId ?? null;
  const [customerId, setCustomerId] = useState(draft && allCustomers.some((c) => c.id === draft.customerId) ? draft.customerId
    : !draft && initialCustomerId && allCustomers.some((c) => c.id === initialCustomerId) ? initialCustomerId
    : allCustomers.find((c) => c.isCash)?.id ?? allCustomers[0]?.id ?? "");
  const customer = allCustomers.find((c) => c.id === customerId);
  /** the invoice's currency is the customer's (decision D of migration 20270112000002) */
  const currency = customer?.currency ?? "SDG";
  const fmt = (v: string) => money(v, currency);
  const listId = customerListId(customer?.priceListId, priceLists) ?? undefined;
  const [lines, setLines] = useState<SaleLine[]>(() => (draft?.lines ?? []).map((l) => ({ ...l, key: nextKey(), priceIssue: null })));
  const [payments, setPayments] = useState<SalePayment[]>(() => (draft && draft.payments.length > 0
    ? draft.payments.map((p) => ({ ...p, key: nextKey(), auto: false }))
    : [{ key: nextKey(), method: "cash" as const, amount: "", auto: true, cashAccountId: boxesFor("cash", boxes, branchId, currency)[0]?.id ?? "", reference: "", attachmentPath: null }]));
  const [discount, setDiscount] = useState(draft && Number(draft.discount) > 0 ? draft.discount : "");
  const [notes, setNotes] = useState(draft?.notes ?? "");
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
  const [problem, setProblem] = useState<string | null>(null);
  // a reopened draft's payments come back as saved amounts (the draft does not record which one was filled by itself, R1-m-6)
  const [notice, setNotice] = useState<string | null>(draft ? t("draftReopened") : null);
  const [errors, setErrors] = useState<SalesErrors>(NO_SALES_ERRORS);
  /** the payments as sent with the last refusal (a payment error names the n-th payment SENT) */
  const [sentPayments, setSentPayments] = useState<string[]>([]);
  const [repricing, setRepricing] = useState(false);
  const [repriceFailed, setRepriceFailed] = useState(false);
  const [draftId, setDraftId] = useState<string | null>(draft?.id ?? null);
  const [savedSig, setSavedSig] = useState<string | null>(null);
  const [markSaved, setMarkSaved] = useState(!!draft);
  /** the invoice another user posted from this draft (R1-I-1): linked, never shown as this user's sale */
  const [elsewhere, setElsewhere] = useState<string | null>(null);
  const [need, setNeed] = useState<SaleApprovalNeed | null>(null);
  /** a credit refusal's approval: the PIN dialog opens only when the user asks for it, so the banner's other ways stay reachable (N5) */
  const [creditNeed, setCreditNeed] = useState<SaleApprovalNeed | null>(null);
  const tokens = useRef<Tokens>({});
  const [uploading, setUploading] = useState<string | null>(null);
  const [uploadError, setUploadError] = useState<string | null>(null);
  const search = useItemSearch(companyId, branchId, listId);
  // the round trip (nav N1 review N6, nav N3): what is on screen is kept when the user leaves the form (a fix link, the menu) and offered
  // back when he returns to a blank form; a posted sale keeps nothing
  const posted = useRef(false);
  const scopeUser = stashScope?.userId ?? null;
  const scopeBranch = stashScope?.branch ?? "all";
  const onScreen = useRef<Omit<SaleStash, "at" | "userId"> | null>(null);
  // fetched in the background once the form is ready, so a refusal's dialog and links are there when needed (N1)
  useEffect(() => {
    const warm = () => { SaleApproval.preload(); CreditFix.preload(); CustomerSetupFix.preload(); };
    const w = window as Window & { requestIdleCallback?: (cb: () => void) => number; cancelIdleCallback?: (id: number) => void };
    if (w.requestIdleCallback) {
      const id = w.requestIdleCallback(warm);
      return () => w.cancelIdleCallback?.(id);
    }
    const id = window.setTimeout(warm, 2000);
    return () => window.clearTimeout(id);
  }, []);
  useEffect(() => {
    onScreen.current = { warehouseId, customerId, draftId, discount, notes, lines, payments };
  });
  useEffect(() => {
    if (!scopeUser) return;
    thawStash(); // a form opened after a sign-out keeps again (the sign-out froze the stash: nav N3 re-review N-1)
    const scope = { userId: scopeUser, branch: scopeBranch };
    const keep = () => {
      if (posted.current) dropSale(window.sessionStorage, companyId, scope);
      else if (onScreen.current) keepSale(window.sessionStorage, companyId, scope, onScreen.current, Date.now());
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
    setErrors(NO_SALES_ERRORS);
    setProblem(null);
    setCredit(null);
    setCreditNeed(null);
    setBranchFix(false);
    setNeedCustomer(false);
    if (linesToo) setServerTotal(null);
  }

  function pick(item: LookupItem | null) {
    if (!item) return;
    const unit = item.units.find((u) => u.itemUnitId === item.matchedItemUnitId) ?? item.units.find((u) => u.factor === "1") ?? item.units[0];
    if (!unit) return;
    const p = unitPrice(unit.price ? { amount: unit.price.amount, currency: unit.price.currency, native: unit.price.native } : null, pricing(currency));
    edited();
    setLines((ls) => addLine(ls, { itemId: item.id, itemUnitId: unit.itemUnitId, name: item.nameAr, unitName: unit.nameAr, code: item.code, taxId: item.taxId ?? null, ...p }, nextKey()));
    search.setQuery("");
  }

  /** The customer changed: his price list may differ, so every line is priced again from it (S21) and the user is told what changed. */
  function chooseCustomer(id: string, list: CustomerRow[] = allCustomers) {
    edited();
    setCustomerId(id);
    search.setQuery(""); // the results on screen were priced from the last customer's list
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
    edited();
    if (warehouses.some((w) => w.id === k.warehouseId)) setWarehouseId(k.warehouseId);
    if (allCustomers.some((c) => c.id === k.customerId)) setCustomerId(k.customerId);
    setLines(k.lines.map((l) => ({ ...l, key: nextKey() })));
    if (k.payments.length > 0) setPayments(k.payments.map((p) => ({ ...p, key: nextKey() })));
    setDiscount(k.discount);
    setNotes(k.notes);
    if (k.draftId) setDraftId(k.draftId);
  }

  /** «أضف عميلاً» (quick add): the new customer joins the list and is chosen for this invoice. */
  function customerAdded(c: CustomerRow) {
    const list = [...allCustomers.filter((x) => x.id !== c.id), c];
    setAdded((a) => [...a.filter((x) => x.id !== c.id), c]);
    setQuickAdd(false);
    chooseCustomer(c.id, list);
    setAddedNotice(tc("quick.added", { name: c.name }));
  }

  /** Every line priced again from `list`. A failure marks every line (submit is blocked) and offers to try again (review I-1). */
  async function reprice(list: string | undefined, cur: "SDG" | "USD" = currency) {
    if (!branchId) return;
    setRepricing(true);
    setNotice(null);
    try {
      const found = new Map<string, LookupItem>();
      for (const code of [...new Set(lines.map((l) => l.code).filter((c): c is string => !!c))]) {
        const r = await fetchLookup(companyId, code, { branchId, listId: list });
        if (!r.ok) throw new Error("lookup");
        for (const it of r.data.items) found.set(it.id, it);
      }
      const priced = (l: SaleLine) => {
        const unit = found.get(l.itemId)?.units.find((u) => u.itemUnitId === l.itemUnitId);
        return unitPrice(unit?.price ? { amount: unit.price.amount, currency: unit.price.currency, native: unit.price.native } : null, pricing(cur));
      };
      const changed = lines.filter((l) => { const p = priced(l); return p.price !== l.price || p.priceIssue !== (l.priceIssue ?? null); }).length;
      // a line picked while the prices were read is priced already from the new list: left as it is (R1-m-2)
      setLines((ls) => ls.map((l) => (found.has(l.itemId) ? { ...l, ...priced(l) } : l)));
      setRepriceFailed(false);
      setNotice(changed > 0 ? t("repriced", { count: changed }) : null);
    } catch {
      setLines((ls) => ls.map((l) => ({ ...l, priceIssue: "repriceFailed" as const })));
      setRepriceFailed(true);
    } finally {
      setRepricing(false);
    }
  }

  function chooseWarehouse(id: string) {
    edited();
    const nextBranch = warehouses.find((w) => w.id === id)?.branchId ?? null;
    setWarehouseId(id);
    setLines([]); // branch prices and stock belong to the warehouse's branch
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
      requestIds.reset();
      tokens.current = {};
      posted.current = true;
      const codes = [...new Set(res.warnings.map((w) => w.code).filter((c) => /^[A-Z_]{3,40}$/.test(c)))];
      router.push(`/${companyId}/sales/invoices/${res.data.id}?saved=1${codes.length ? `&warn=${codes.join(".")}` : ""}`);
      return true;
    }
    if (!res) {
      setErrors(NO_SALES_ERRORS); // the request failed: form.error says why (offline, or a page older than the server: reload)
      return false;
    }
    const d = (res.detail ?? {}) as { draftId?: string; context?: SaleApprovalNeed["context"]; errors?: Parameters<typeof applyListPrices>[1];
      status?: string; by?: string; id?: string };
    if (typeof d.draftId === "string") {
      setDraftId(d.draftId);
      if (res.code !== "DOCUMENT_NOT_DRAFT") setMarkSaved(true); // the refusal kept the sale as a draft: the screen as it stands is saved
    }
    // R1-I-1: the draft was posted by another user (or changed by one before this post): never a success, show which invoice
    if (res.code === "DOCUMENT_NOT_DRAFT" && d.status === "posted" && typeof d.id === "string") setElsewhere(d.id);
    // cancelled elsewhere: the id goes, the form's content stays, the next press saves a new draft
    if (res.code === "DOCUMENT_NOT_DRAFT" && d.status === "cancelled") {
      setDraftId(null);
      requestIds.reset();
    }
    if (isRequestConflict(res)) {
      requestIds.reset();
      setErrors({ ...NO_SALES_ERRORS, form: t("requestConflict") });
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
    if (res.code === "APPROVAL_REQUIRED" && d.context?.type === "sales_invoice") setNeed({ kind: "discount", context: d.context, why: mapped.form ?? "" });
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
    setErrors(mapped);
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
    setElsewhere(null);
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
      companyId, warehouseId, customerId: customerId || undefined, currency, notes: notes.trim() || undefined, discount: discount.trim() || undefined,
      draftId: draftId ?? undefined, expectedTotal: total, ...(hasUsd && usd ? { usdRate: usd.rate } : {}),
      lines: lines.map((l) => ({ itemId: l.itemId, itemUnitId: l.itemUnitId, qty: l.qty, unitPrice: l.price ?? "" })),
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
      const res = await form.submit({ ...body, requestId: requestIds.forAttempt(JSON.stringify(body)) });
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
      const res = await postSaleDraftAction({ companyId, invoiceId: draftId, approval: tokens.current, ...(hasUsd && usd ? { usdRate: usd.rate } : {}) }).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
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
    if (res?.ok) {
      setDraftId(null);
      setSavedSig(null);
      requestIds.reset();
      setNotice(t("draftDiscarded"));
    } else if (res && (res.code === "VALIDATION_FAILED" || res.code === "DOCUMENT_NOT_DRAFT")) {
      // posted by an earlier press whose answer was lost (a posted invoice needs a reason), or cancelled already (review m-2)
      setDraftId(null);
      setErrors({ ...NO_SALES_ERRORS, form: t("draftPosted") });
    } else setErrors({ ...NO_SALES_ERRORS, form: res ? salesErrorsOf(ts, te, res, { currency }).form : te("network") });
  }

  const pending = form.pending || locked;
  // the sale as its draft holds it (a refusal saved it, or it was reopened): leaving then loses nothing, so a fix link of the refusal
  // («استلم مخزوناً»…) is not asked about (CI e2e fix-links:26); an edit after that is unsaved again
  const screenSig = JSON.stringify([warehouseId, customerId, discount, notes, lines, payments]);
  if (markSaved) {
    setMarkSaved(false);
    setSavedSig(screenSig);
  }
  const paymentError = (key: string) => {
    const n = sentPayments.indexOf(key);
    return n >= 0 ? errors.payments[n + 1] : undefined;
  };
  const lineProblem = (l: SaleLine, i: number) => {
    const p = figures.problems.line[i + 1];
    // a pound-priced item on a dollar invoice needs the rate too (nav round N1): said in those words
    const mine = p ? t(p === "noRate" && currency === "USD" ? "lineProblem.noRateUsdInvoice" : `lineProblem.${p}`) : undefined;
    return [mine, errors.lines[i + 1]].filter(Boolean).join(" · ") || undefined;
  };

  // a credit refusal (limit or overdue): collect from the customer, or raise his limit, and come back to this same draft (principle 2)
  const back = draftId ? `/${companyId}/sales/new?draft=${draftId}` : customer && !customer.isCash ? `/${companyId}/sales/new?customer=${customer.id}` : `/${companyId}/sales/new`;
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
  const usdBoxes = currency === "USD" ? boxes.filter((b) => b.currency === "USD" && (!branchId || b.branchId === branchId)) : [];
  const usdNoRateNow = currency === "USD" && !usd;
  const usdNoBox = currency === "USD" && usdBoxes.length === 0;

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
      {problem ? (
        <Alert tone="error" action={needCustomer && canManageCustomers ? <Button type="button" variant="ghost" icon="plus" onClick={() => setQuickAdd(true)}>{t("addCustomer")}</Button>
          : plan.problem === "noRate" && problem === t("usdProblem.noRate") ? <FixLink fix={{ id: "rate" }} /> : undefined}>{problem}</Alert>
      ) : null}
      {form.requestFailed && form.error ? <Alert tone="error">{form.error}</Alert> : null}
      {errors.form ? (
        <Alert tone="error" action={elsewhere ? <Button variant="ghost" href={`/${companyId}/sales/invoices/${elsewhere}`}>{t("openPosted")}</Button> : creditActions ?? <FixLink refusal={errors.refusal} />}>
          {errors.form}
        </Alert>
      ) : null}
      {notice ? <Alert tone="info">{notice}</Alert> : null}
      {addedNotice ? <Alert tone="success">{addedNotice}</Alert> : null}
      {usd && lines.some((l) => l.priceIssue === "noRate") && !repricing ? (
        <Alert tone="info" action={<Button type="button" variant="ghost" onClick={() => void reprice(listId)}>{t("repriceNow")}</Button>}>{t("rateArrived")}</Alert>
      ) : null}
      {repriceFailed ? (
        <Alert tone="error" action={<Button type="button" variant="ghost" disabled={repricing} onClick={() => void reprice(listId)}>{t("repriceRetry")}</Button>}>
          {t("repriceFailed")}
        </Alert>
      ) : null}
      {draftId ? (
        <Alert tone="warning" action={canCancelDraft ? <Button type="button" variant="ghost" disabled={pending} onClick={() => void discardDraft()}>{t("discardDraft")}</Button> : undefined}>
          {t("draftKept")}
        </Alert>
      ) : null}
      <Card>
        <Stack>
          <Row>
            <Select label={t("warehouse")} value={warehouseId} onChange={(e) => chooseWarehouse(e.target.value)} error={errors.fields.warehouse_id}
              options={warehouses.map((w) => ({ value: w.id, label: `${w.name} (${w.code})` }))} />
            <Select label={t("customer")} value={customerId} onChange={(e) => { setAddedNotice(null); void chooseCustomer(e.target.value); }} error={errors.fields.customer_id} disabled={repricing}
              options={allCustomers.map((c) => ({ value: c.id, label: c.isCash ? t("cashCustomer") : `${c.name} (${c.code})${c.currency === "USD" ? " · USD" : ""}` }))} />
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
          <ItemPicker label={t("addItem")} hint={t("pickHint")} query={search.query} onQueryChange={search.setQuery} options={search.options}
            onPick={(o) => pick(search.byId(o.id))} onEnter={(code) => search.enter(code, pick)} loading={search.loading}
            loadingLabel={t("loading")} emptyLabel={t("noItem")} countLabel={ui.pickerCount} inputRef={pickerInput}
            emptyBelow />
          {search.query.trim() && !search.loading && search.options.length === 0 ? (
            // an empty catalogue is a dead end without this (final review S4): «أضف صنفاً» (or who can), and back here with the lines kept
            <Alert tone="info" action={<FixLink fix={{ id: "items" }} />}>{t("noItem")}</Alert>
          ) : null}
          <LineItemsGrid
            label={t("linesLabel")}
            rows={lines}
            rowKey={(l) => l.key}
            emptyLabel={t("noLines")}
            onAdd={() => pickerInput.current?.focus()}
            addLabel={t("addItem")}
            onRemove={(l) => { edited(); setLines((ls) => ls.filter((x) => x.key !== l.key)); }}
            removeLabel={(l) => t("remove", { item: l.name })}
            removeHeader={t("removeHeader")}
            addedMessage={ui.lineAdded}
            removedMessage={ui.lineRemoved}
            errorSummary={ui.tableErrors}
            rowErrors={lineProblem}
            columns={[
              { key: "item", header: t("item"), kind: "name", cell: (l) => <bdi>{l.name} — {l.unitName}</bdi> },
              { key: "qty", header: t("qty"), kind: "num", size: "s",
                cell: (l) => <CellInput label={`${t("qty")} ${l.name}`} inputMode="decimal" dir="ltr" value={l.qty}
                  onChange={(e) => { edited(); setLines((ls) => ls.map((x) => (x.key === l.key ? { ...x, qty: e.target.value } : x))); }} /> },
              { key: "price", header: t("price"), kind: "num", cell: (l) => (l.price === null ? "—" : <bdi dir="ltr">{fmt(l.price)}</bdi>) },
              { key: "tax", header: t("tax"), kind: "num", cell: (l) => {
                const f = figures.lines[lines.indexOf(l)];
                return f && f.tax !== "0.00" ? <bdi dir="ltr">{fmt(f.tax)}</bdi> : "—";
              } },
              { key: "total", header: t("lineTotal"), kind: "num", cell: (l) => {
                const f = figures.lines[lines.indexOf(l)];
                return f ? <bdi dir="ltr">{fmt(f.total)}</bdi> : "—";
              } },
            ]}
            totals={{ total: <bdi dir="ltr" data-testid="sale-total">{fmt(total)}</bdi> }}
          />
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
          {uploadError ? <Alert tone="error">{uploadError}</Alert> : null}
          {errors.fields.payments ? <Alert tone="error" action={<FixLink refusal={errors.refusal} />}>{errors.fields.payments}</Alert> : null}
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
                    <Select label={t("box")} value={p.cashAccountId} onChange={(e) => setPayment(p.key, { cashAccountId: e.target.value })}
                      options={options.map((b) => ({ value: b.id, label: b.name }))} hint={options.length === 0 ? t("noBoxForMethod") : undefined} />
                  ) : null}
                </Row>
                {p.method !== "credit" && options.length === 0 ? <FixLink fix={{ id: "cash" }} /> : null}
                {p.method === "bank" ? (
                  <Row>
                    <TextInput label={t("reference")} dir="ltr" autoComplete="off" maxLength={120} value={p.reference}
                      onChange={(e) => setPayment(p.key, { reference: e.target.value })} />
                    <FileInput label={t("attachment")} buttonLabel={t("attachmentButton")} accept={ATTACHMENT_TYPES.join(",")}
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
          <TextInput label={t("notes")} maxLength={400} value={notes} onChange={(e) => { edited(); setNotes(e.target.value); }} />
        </Stack>
      </Card>

      <Button variant="primary" type="submit" block pending={pending} disabled={repricing} pendingLabel={t("submitting")}>{t("submit")}</Button>
      {branchId && need ? (
        <SaleApproval need={need} companyId={companyId} branchId={branchId} onToken={postApproved}
          onClose={() => setNeed(null)} />
      ) : null}
    </Form>
    {canManageCustomers && quickAdd ? <CustomerQuickAdd companyId={companyId} open onClose={() => setQuickAdd(false)} onAdded={customerAdded} /> : null}
    </FixBack.Provider>
  );
}
