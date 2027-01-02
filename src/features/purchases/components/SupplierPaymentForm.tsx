"use client";

import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { useNegativeCash } from "@/components/NegativeCash";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FileInput } from "@/components/ui/FileInput";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { CellCheckbox, CellInput, RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { Actions, Stack } from "@/components/ui/layout";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import { uploadPaymentAttachmentAction } from "@/features/sales/actions";
import { ATTACHMENT_TYPES, attachmentProblem } from "@/features/sales/attachment";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { usePlace } from "@/lib/hooks/usePlace";
import { useSettledChoice } from "@/lib/hooks/useSettledChoice";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { DocumentPlace } from "@/lib/branch/document-default";
import type { Currency } from "@/types/purchases";
import type { CashBoxRef } from "@/types/sales";
import { postSupplierPaymentAction, supplierDebtsAction } from "../actions";
import { apItemCap, apItemKey, askedDebt, autoAllocations, badNumber, centsText, checkPlan, DEBT_PARAM, oldestFirst, typed } from "../purchase-model";
import type { Allocation, ApItem } from "../purchase-model";
import type { BankChange } from "../supplier-identity-model";
import { askSurplus } from "../surplus";
import type { Surplus } from "../surplus";
import { NO_PURCHASE_ERRORS, purchaseErrorsOf } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";
import { day, money } from "./format";
import { AT_PARAM, carryBranch, withoutPlace } from "@/lib/branch/current-branch";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";

// rare: fetched when a payment first needs it (the first-load budget)
const SurplusDialog = lazyRetry(() => import("./SurplusDialog").then((m) => m.SurplusDialog));

type Mode = "auto" | "pick" | "account";
type Upload = { state: "none" } | { state: "uploading" } | { state: "ready"; path: string; name: string } | { state: "error"; message: string };

/**
 * «سدّد المورد» (PRD 05 §5, T005 Task 6 C/D). The supplier's open debts (invoices and opening balances: report_ar_aging's mirror) are
 * listed with their due date; the payment goes to the oldest first (the server's plan), or to the debts ticked (each amount editable), or
 * on account (an advance). An earned discount is allocated with the money and must be covered by the named debts (exceeds_allocated):
 * with a discount the plan is always sent by name, so a discount on an opening balance names the opening (carry 6). The Bankak receipt
 * image is attached. A USD supplier paid from a pound box settles his USD invoices in full only (the server's rule; the screen says so).
 * M6: a supplier whose bank data changed in the last 30 days (`bankChange`, from the page) is warned about before paying - the day, the
 * member who changed it and the data now - so the account is confirmed with the supplier first; bank data entered for the first time in
 * those days is said calmly (an information line in its own words, no warning). The payment is never refused for either.
 * Opened from a document (`document`, a debt's own id): that debt is the one picked, with what it still owes as the amount, and it is named in the
 * request; one that is not among his open debts is ignored. From a pound box for a dollar debt the amount is asked for (the server says the figure).
 * T014-3: above what he is owed the server refuses and the form asks whether the surplus is an advance; «مقدّم على حسابه» is that yes already.
 */
function SupplierPaymentFormBody({ companyId, suppliers, boxes, place, initialSupplier, initialItems, document: wanted, back, onPaid }: {
  companyId: string; suppliers: { id: string; label: string; currency: Currency; bankChange?: BankChange }[];
  boxes: CashBoxRef[];
  /** the document's branch (R42) and the branches' names: the form starts on that branch's own, or on none and says so */
  place: DocumentPlace;
  initialSupplier?: string;
  initialItems?: ApItem[] | null; /** the debt it was opened for («سدّد المورد» of an invoice or a bill) */ document?: string; back?: string | null; onPaid?: () => void;
}) {
  const created = useFormCreated();
  const t = useTranslations("purchases.pay");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const at = usePlace(place);
  const router = useRouter();
  const notify = useNotify();
  const ids = useDocumentRequestId();
  const busy = useRef(false);
  const first = suppliers.some((s) => s.id === initialSupplier) ? initialSupplier! : suppliers[0]?.id ?? "";
  const [supplierId, setSupplierId] = useState(first);
  const cur = suppliers.find((s) => s.id === supplierId)?.currency ?? "SDG";
  const bankChange = suppliers.find((s) => s.id === supplierId)?.bankChange;
  const usable = boxes.filter((b) => b.currency === cur || b.currency === "SDG");
  // until a box is chosen or an amount typed: a box of the document's branch, there the supplier's currency before pounds
  const here = usable.filter((b) => b.branchId === place.branchId);
  /** the debt it was opened for, until another supplier is chosen or it is paid */
  const [asked, setAsked] = useState(() => (first === initialSupplier ? askedDebt(initialItems, wanted) : null));
  const boxOf = useSettledChoice((here.find((b) => b.currency === cur) ?? here[0])?.id ?? "", asked !== null);
  const boxId = boxOf.value;
  const box = usable.find((b) => b.id === boxId) ?? null;
  const invoicesOnly = cur === "USD" && box?.currency === "SDG";
  const [items, setItems] = useState<{ supplier: string; list: ApItem[] | null | "loading" }>({ supplier: first, list: initialItems === undefined ? null : initialItems });
  const [mode, setMode] = useState<Mode>(asked ? "pick" : "auto");
  const [amount, setAmount] = useState(asked && !invoicesOnly ? asked.amount : "");
  const [discount, setDiscount] = useState("");
  const [reference, setReference] = useState("");
  const [picked, setPicked] = useState<{ key: string; amount: string }[]>(asked ? [asked] : []);
  const [upload, setUpload] = useState<Upload>({ state: "none" });
  const [errors, setErrors] = useErrorState<PurchaseErrors>(NO_PURCHASE_ERRORS);
  const [expected, setExpected] = useState<string | null>(null);
  const [surplus, setSurplus] = useState<{ asked: Surplus; again: boolean; answer: (yes: boolean) => void } | null>(null);
  /** something was paid here: the way back to where he came from stays on the page */
  const [paid, setPaid] = useState(false);
  const [pending, setPending] = useState(false);
  const cash = useNegativeCash();

  // the page is kept alive and read again («سدّد المورد» pressed again, another branch): its debts replace the ones shown. Not by a new form: the
  // request of an answer that was lost is this form's, and so is what he typed. What the form filled in follows, what he wrote stays, and it is said.
  const [read, setRead] = useState(initialItems);
  const [news, setNews] = useState<string | null>(null);
  if (read !== initialItems && !pending) {
    setRead(initialItems);
    const now = askedDebt(initialItems, wanted);
    const mine = items.supplier === first && supplierId === first;
    if (mine && asked) {
      const row = picked.length === 1 && picked[0].key === asked.key && picked[0].amount === asked.amount;
      const untouched = row && mode === "pick" && discount === "" && amount === (invoicesOnly ? "" : asked.amount);
      if (now || initialItems || untouched) setItems({ supplier: first, list: initialItems ?? null });
      if (now && now.amount !== asked.amount) {
        setAsked(now);
        if (untouched || (row && invoicesOnly)) setPicked([now]);
        if (untouched && !invoicesOnly) setAmount(now.amount);
        setNews(t(untouched ? "debtChanged" : "debtChangedKept", { was: money(asked.amount, cur), now: money(now.amount, cur) }));
      } else if (!now && (initialItems || untouched)) {
        setAsked(null); setMode("auto"); setPicked([]); setAmount(""); setDiscount("");
        boxOf.release();
        setNews(initialItems ? t("debtGone") : null);
      }
      setExpected(null);
    } else if (mine && picked.length === 0 && discount === "") {
      setItems({ supplier: first, list: initialItems ?? null });
      // it could not be read when the page was opened for it
      if (now && !paid && amount === "" && mode === "auto") { setAsked(now); setMode("pick"); setPicked([now]); if (!invoicesOnly) setAmount(now.amount); boxOf.settle(); setNews(null); }
    }
  }

  const debts = items.supplier === supplierId && Array.isArray(items.list) ? oldestFirst(items.list) : [];
  const picking = mode === "pick" && (!invoicesOnly || asked !== null);
  const plan = checkPlan(debts, picking ? picked : [], amount, discount);
  // the earned discount as typed, normalised once (I-2): a value that is not a number is refused on its field, never dropped
  const discountText = typed(discount);
  const withDiscount = !invoicesOnly && Number(discountText) > 0;

  async function load(id: string) {
    const res = await supplierDebtsAction({ companyId, supplierId: id }).catch(() => null);
    setItems((x) => (x.supplier === id ? { supplier: id, list: res?.ok ? res.data.items : null } : x));
  }
  function edited() { setErrors(NO_PURCHASE_ERRORS); setExpected(null); }
  /** the amount is the one the form filled in, or would have */
  const filled = asked !== null && amount === (invoicesOnly ? "" : asked.amount);
  /** what an amount and a discount pay on that debt, at most what it owes */
  const share = (a: string, d: string) => { const s = autoAllocations(debts.filter((x) => apItemKey(x) === asked?.key), typed(a), typed(d))?.allocations[0]?.amount, most = asked?.amount ?? ""; return s && Number(s) < Number(most) ? s : most; };
  /** a part payment typed above is a part of that debt: its line follows until it is edited itself, or another debt is ticked */
  function retype(a: string, d: string) {
    edited();
    boxOf.settle();
    setAmount(a);
    setDiscount(d);
    if (asked && !invoicesOnly && picked.length === 1 && picked[0].key === asked.key && (picked[0].amount === share(amount, discount) || plan.problems[asked.key] === "exceeds")) setPicked([{ key: asked.key, amount: share(a, d) }]);
  }
  function chooseBox(id: string) {
    edited();
    // dollars filled in are not pounds: they go with a dollar box and come back with one
    const pounds = cur === "USD" && usable.find((b) => b.id === id)?.currency === "SDG";
    if (asked && filled) setAmount(pounds ? "" : asked.amount);
    if (asked && pounds && mode === "account") setMode("pick"); // no advance from there
    boxOf.choose(id);
  }
  function chooseSupplier(id: string) {
    edited();
    setNews(null);
    setPicked([]);
    if (asked) { setAsked(null); setMode("auto"); if (filled) { setAmount(""); boxOf.release(); } }
    setSupplierId(id);
    setItems({ supplier: id, list: "loading" });
    void load(id);
    const c = suppliers.find((s) => s.id === id)?.currency ?? "SDG";
    const next = boxes.filter((b) => b.currency === c || b.currency === "SDG");
    // a box that does not fit his currency: under a typed amount no other takes its place, the person chooses one
    if (!next.some((b) => b.id === boxOf.kept)) boxOf.refit((amount.trim() !== "" && !filled) || discount.trim() !== "");
  }
  async function attach(file: File) {
    const problem = attachmentProblem(file);
    if (problem) return setUpload({ state: "error", message: problem === "size" ? t("imageTooBig") : t("imageType") });
    setUpload({ state: "uploading" });
    const fd = new FormData();
    fd.set("companyId", companyId);
    fd.set("file", file);
    const res = await uploadPaymentAttachmentAction(fd).catch(() => null);
    setUpload(res?.ok ? { state: "ready", path: res.data.path, name: file.name } : { state: "error", message: t("imageFailed") });
  }

  /** absent = the server's oldest-first plan; [] = on account; else named. A discount always names its debts (carry 6). */
  function allocations(): Allocation[] | undefined | "bad" {
    if (invoicesOnly && !picking) return undefined;
    if (mode === "account") return withDiscount ? "bad" : [];
    if (picking) {
      const byKey = new Map(debts.map((d) => [apItemKey(d), d]));
      return picked.map((p) => {
        const d = byKey.get(p.key)!;
        return { documentType: d.kind === "invoice" ? "purchase_invoice" : "supplier_credit", documentId: (d.kind === "invoice" ? d.invoice_id : d.credit_id) ?? "", amount: typed(p.amount) };
      });
    }
    if (withDiscount) return autoAllocations(debts, amount, discountText)?.allocations ?? "bad";
    return undefined;
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current) return;
    edited();
    boxOf.settle();
    if (!boxId) return setErrors({ ...NO_PURCHASE_ERRORS, fields: { cash_account_id: at.chooseBox } });
    if (!(Number(typed(amount)) > 0)) return setErrors({ ...NO_PURCHASE_ERRORS, fields: { amount: t("amountRequired") } });
    if (badNumber(discount)) return setErrors({ ...NO_PURCHASE_ERRORS, fields: { discount_earned: t("discountInvalid") } });
    if (invoicesOnly && Number(discountText) > 0) return setErrors({ ...NO_PURCHASE_ERRORS, form: t("discountNotHere") });
    if (picking && (picked.length === 0 || Object.keys(plan.problems).length > 0 || (plan.rest === null && !invoicesOnly))) return setErrors({ ...NO_PURCHASE_ERRORS, form: t("fixSplit") });
    if (withDiscount && (picking ? plan.discountUncovered : false)) return setErrors({ ...NO_PURCHASE_ERRORS, form: t("discountUncovered") });
    const allocs = allocations();
    if (allocs === "bad") return setErrors({ ...NO_PURCHASE_ERRORS, form: t("discountOnAccount") });
    if (upload.state === "uploading") return;
    const body = {
      supplierId, cashAccountId: boxId, amount: typed(amount), ...(reference.trim() ? { reference: reference.trim() } : {}),
      ...(withDiscount ? { discountEarned: discountText } : {}), ...(upload.state === "ready" ? { attachmentPath: upload.path } : {}),
      ...(allocs !== undefined ? { allocations: allocs } : {}),
    };
    busy.current = true;
    setPending(true);
    let stale = false;
    let yes = false;
    const ask = async (asked: Surplus, again: boolean) => {
      yes = await new Promise<boolean>((answer) => setSurplus({ asked, again, answer }));
      setSurplus(null);
      return yes;
    };
    const res = await askSurplus(cash.ask(postSupplierPaymentAction), ask)({ companyId, ...body, requestId: ids.get() }).catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    busy.current = false;
    setPending(false);
    if (res?.ok) {
      ids.reset();
      created();
      const d = res.data as { id?: string; number?: string; replayed?: boolean; unallocated?: number | string; currency?: Currency } | null;
      // what the server left unallocated, not the figure he was asked about: the debt may have changed while the question was open
      const left = yes && Number(d?.unallocated ?? 0) > 0 ? money(String(d!.unallocated), d!.currency ?? cur) : null;
      setPaid(true);
      setNews(null);
      if (asked) { setAsked(null); setMode("auto"); }
      onPaid?.();
      const doc = { id: String(d?.id ?? ""), label: String(d?.number ?? ""), href: d?.id ? carryBranch(`/${companyId}/purchases/payments/${d.id}`, window.location.search) : undefined };
      if (d?.replayed === true) notify.warning(te("recorded.again", { number: String(d.number ?? "") }), doc, { op: "again", testId: "payment-done" });
      else notify.success(left ? t("doneAdvance", { number: String(d?.number ?? ""), left }) : t("done", { number: String(d?.number ?? "") }), { doc, testId: "payment-done" });
      boxOf.release();
      setAmount(""); setDiscount(""); setReference(""); setPicked([]); setUpload({ state: "none" });
      void load(supplierId);
      // the next payment on this page is no longer the invoice's («سدّد» of an invoice, ?at=): back to the shell's branch
      const at = new URLSearchParams(withoutPlace(window.location.search)), from = new URLSearchParams(window.location.search);
      at.delete(DEBT_PARAM);
      if (from.has(AT_PARAM) || from.has(DEBT_PARAM)) router.replace(`${window.location.pathname}?${at}`, { scroll: false });
      router.refresh();
      return;
    }
    if (ids.refused(res)) return;
    const exp = (res?.ok === false ? ((res.detail as { errors?: { field?: string; code?: string; expected?: unknown }[] } | undefined)?.errors ?? []) : [])
      .find((x) => (x.field === "amount" && x.code === "not_fully_allocated") || (invoicesOnly && x.field === "allocations" && x.code === "exceeds_amount"));
    setExpected(exp && (typeof exp.expected === "number" || typeof exp.expected === "string") ? String(exp.expected) : null);
    setErrors(res ? purchaseErrorsOf(tp, te, res, { currency: box?.currency ?? cur, shown: ["amount", "cash_account_id", "supplier_id", "discount_earned"] })
      : { ...NO_PURCHASE_ERRORS, form: te(stale ? "staleVersion" : "network") });
  }

  if (suppliers.length === 0) return <Alert tone="info" action={<FixLink fix={{ id: "suppliers" }} />}>{t("noSuppliers")}</Alert>;
  const debtName = (d: ApItem) => (d.kind === "invoice" ? t("debt.invoice", { number: d.number ?? "—", ref: d.supplier_invoice_no ?? "" }) : d.source_type === "purchase_expense" ? t("debt.bill", { number: d.number ?? "—", ref: d.supplier_invoice_no ?? "" }) : d.reference ? t("debt.openingRef", { reference: d.reference }) : t("debt.opening"));

  return (
    <Card>
      <Form onSubmit={submit}>
        <LeaveGuard when={(filled ? picked.length !== 1 || picked[0].key !== asked?.key || picked[0].amount !== asked.amount : amount.trim() !== "" || picked.length > 0) && !pending} messages={ui.leave} />
        {paid && back ? <Actions><Button href={back}>{t("returnBack")}</Button></Actions> : null}
        <RecordedBefore answer={ids.earlier} list={`/${companyId}/purchases/payments`} open={(id) => `/${companyId}/purchases/payments/${id}`} />
        <ErrorAlert error={errors.form} refusal={errors.refusal} testId="purchase-error" />
        <SearchSelect label={t("supplier")} options={suppliers.map((s) => ({ value: s.id, label: s.label }))} messages={ui.select} value={supplierId}
          onChange={chooseSupplier} error={errors.fields.supplier_id} />
        {news ? <Alert tone="warning"><span data-testid="debt-refreshed">{news}</span></Alert> : null}
        {bankChange ? (
          <Alert tone={bankChange.kind === "entered" ? "info" : "warning"}>
            {bankChange.kind === "entered" ? (
              <span data-testid="payment-bank-entered">
                {bankChange.by ? t("bankEntered", { day: day(bankChange.day), who: bankChange.by }) : t("bankEnteredNoName", { day: day(bankChange.day) })}
              </span>
            ) : (
              <span data-testid="payment-bank-changed">
                {bankChange.by ? t("bankChanged", { day: day(bankChange.day), who: bankChange.by }) : t("bankChangedNoName", { day: day(bankChange.day) })}
                {" "}{t("bankConfirm")}
              </span>
            )}
            {bankChange.bankName || bankChange.accountNo || bankChange.iban ? (
              <><br /><bdi>{t("bankNow", { bank: [bankChange.bankName, bankChange.accountNo, bankChange.iban].filter(Boolean).join(" · ") })}</bdi></>
            ) : <><br />{t("bankNowNone")}</>}
          </Alert>
        ) : null}
        <Select label={t("box")} value={boxId} onChange={(e) => chooseBox(e.target.value)} error={errors.fields.cash_account_id} hint={at.boxHint(boxId, usable)}
          options={[...(boxId || usable.length === 0 ? [] : [{ value: "", label: at.chooseBox }]), ...usable.map((b) => ({ value: b.id, label: at.label(`${b.name}${b.currency !== "SDG" ? ` (${b.currency})` : ""}`, b.branchId) }))]} />
        {usable.length === 0 ? <Alert tone="warning" action={<FixLink fix={{ id: "cash" }} />}>{t("noBox")}</Alert> : null}
        <TextInput label={t("amount", { currency: box?.currency ?? cur })} inputMode="decimal" dir="ltr" autoComplete="off" value={amount}
          onChange={(e) => retype(e.target.value, discount)} error={errors.fields.amount} />
        {expected ? <Button type="button" onClick={() => { boxOf.settle(); setAmount(expected); edited(); }}>{t("useExpected", { amount: expected })}</Button> : null}
        {invoicesOnly ? <Alert tone="info">{t("invoicesOnly")}</Alert> : (
          <TextInput label={t("discount", { currency: cur })} hint={t("discountHint")} inputMode="decimal" dir="ltr" autoComplete="off" value={discount}
            onChange={(e) => retype(amount, e.target.value)} error={errors.fields.discount_earned} />
        )}
        {invoicesOnly && !asked ? null : (
          <RadioGroup legend={t("modeLabel")} name="pay-mode" value={mode} onChange={(v) => { edited(); setMode(v as Mode); }}
            options={[{ value: "auto", label: t("modeAuto") }, { value: "pick", label: t("modePick") }, ...(invoicesOnly ? [] : [{ value: "account", label: t("modeAccount") }])]} />
        )}
        <Stack>
          <Heading>{t("debts")}</Heading>
          {items.list === "loading" ? <Text variant="meta">{t("loading")}</Text>
            : items.list === null ? <Text variant="meta">{t("unknown")}</Text>
            : debts.length === 0 ? <Text variant="meta">{t("none")}</Text> : (
              <DataTable label={t("debts")} rows={debts} rowKey={apItemKey} editable={picking} gridFrom="md" rowAttrs={(d) => ({ "data-testid": `debt-${d.number ?? d.credit_id}` })}
                rowError={(d) => (picking ? (plan.problems[apItemKey(d)] === "exceeds" ? t("exceeds", { open: money(centsText(apItemCap(d)), d.currency) }) : plan.problems[apItemKey(d)] ? t("invalid") : undefined) : undefined)}
                errorSummary={ui.tableErrors} columns={[
                  { key: "pick", header: t("pick"), kind: "actions", hidden: !picking, cell: (d) => <CellCheckbox label={t("pickDebt", { debt: debtName(d) })}
                    checked={picked.some((p) => p.key === apItemKey(d))} onChange={(on) => { edited(); boxOf.settle(); setPicked((ps) => (on ? [...ps, { key: apItemKey(d), amount: centsText(apItemCap(d)) }] : ps.filter((p) => p.key !== apItemKey(d)))); }} /> },
                  { key: "debt", header: t("debtColumn"), kind: "name", cell: (d) => debtName(d) },
                  { key: "date", header: t("date"), cell: (d) => <bdi dir="ltr">{day(d.doc_date)}</bdi> },
                  { key: "due", header: t("due"), cell: (d) => { const due = d.effective_due_date ?? d.due_date; return due ? <bdi dir="ltr">{day(due)}</bdi> : t("noDue"); } },
                  { key: "owed", header: t("owed"), kind: "num", cell: (d) => <bdi dir="ltr">{money(String(d.owed), d.currency)}</bdi> },
                  { key: "amount", header: t("payColumn"), kind: "num", size: "m", hidden: !picking, cell: (d) => {
                    const p = picked.find((x) => x.key === apItemKey(d));
                    return p ? <CellInput label={t("payDebt", { debt: debtName(d) })} value={p.amount} onChange={(e) => { edited(); setPicked((ps) => ps.map((x) => (x.key === p.key ? { ...x, amount: e.target.value } : x))); }} /> : "";
                  } },
                ]} />
            )}
          {items.list !== "loading" && debts.some((d) => d.effective_due_date) ? <Text variant="meta" testId="pay-order-note">{t("orderNote")}</Text> : null}
          {picking && !invoicesOnly ? <Text testId="pay-reconcile">{plan.rest === null ? t("overAssigned", { assigned: money(plan.assigned, cur) }) : t("reconcile", { assigned: money(plan.assigned, cur), rest: money(plan.rest, cur) })}</Text> : null}
          {mode === "account" && !invoicesOnly ? <Text variant="meta">{t("advanceNote")}</Text> : null}
          {mode === "auto" && !invoicesOnly ? <Text variant="meta">{t("autoNote")}</Text> : null}
        </Stack>
        <TextInput label={t("reference")} dir="ltr" autoComplete="off" maxLength={120} value={reference} onChange={(e) => setReference(e.target.value)} hint={t("referenceHint")} />
        <FileInput messages={ui.file} label={t("image")} buttonLabel={t("imageButton")} accept={ATTACHMENT_TYPES.join(",")} loadingHint={t("imageLoading")} acceptHint={t("imageHint")}
          statusTestId="payment-image" disabled={upload.state === "uploading"} onFile={(f) => void attach(f)}
          statusText={upload.state === "ready" ? t("imageReady", { name: upload.name }) : upload.state === "uploading" ? t("imageUploading") : upload.state === "error" ? upload.message : ""} />
        <Actions>
          <Button variant="primary" type="submit" block pending={pending} pendingLabel={t("posting")} disabled={!supplierId || usable.length === 0 || upload.state === "uploading"}>{t("submit")}</Button>
        </Actions>
      </Form>
      {surplus ? <SurplusDialog asked={surplus.asked} again={surplus.again} onAnswer={surplus.answer} /> : null}
      {cash.dialog}
    </Card>
  );
}

/**
 * SupplierPaymentForm that opens empty on the next visit after a successful create (FreshForm, final fix wave 2), and starts over when the page,
 * kept alive, is opened for another document or for none. The address losing a document that was just paid is no such opening.
 */
export function SupplierPaymentForm(props: Omit<Parameters<typeof SupplierPaymentFormBody>[0], "onPaid">) {
  const [of, setOf] = useState({ document: props.document, paid: false, n: 0 });
  if (of.document !== props.document) setOf({ document: props.document, paid: false, n: of.paid && !props.document ? of.n : of.n + 1 });
  return <FreshForm key={of.n}><SupplierPaymentFormBody {...props} onPaid={() => setOf((x) => ({ ...x, paid: true }))} /></FreshForm>;
}
