"use client";

// «سجّل مصروفًا جديدًا» (T013 PR 4b): an expense of an import paid from a box, or owed to a supplier with the tax he charged. A part of the distribution window, or a window of its own from
// the report. Fetched when it is first opened; the request's id and the word of a lost answer are in the page's first load (KeptRequests).
import { useLocale, useTranslations } from "next-intl";
import { useCallback, useEffect, useState } from "react";
import type { FormEvent } from "react";
import { useNegativeCash } from "@/components/NegativeCash";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DateInput } from "@/components/ui/DateInput";
import { FormDialog } from "@/components/ui/dialogs";
import { FileInput } from "@/components/ui/FileInput";
import { Checkbox, RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import { uploadPaymentAttachmentAction } from "@/features/sales/actions";
import { ATTACHMENT_TYPES, attachmentProblem } from "@/features/sales/attachment";
import type { ActionResult } from "@/lib/actions/result";
import { carryBranch } from "@/lib/branch/current-branch";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useNotify } from "@/lib/hooks/useNotify";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { ImportAccount, NewExpenseAnswer, NewExpenseForm } from "@/types/import-expense";
import { newExpenseFormAction, postImportExpenseAction } from "../actions";
import { AUTO_DUE, dueDateMode, dueDateProblem, dueFrom, dueHint, editDueDate, shownDueDate } from "../purchase-model";
import type { DueDateState } from "../purchase-model";
import { day, money } from "./format";
import type { ClaimRequests } from "./KeptRequests";
import { expenseBody, expenseSums, filledTax } from "./new-expense";
import { newExpenseErrorsOf, NO_NEW_EXPENSE_ERRORS } from "./new-expense-errors";
import type { NewExpenseErrors } from "./new-expense-errors";

export type NewExpensePlace = { companyId: string; /** the branch a supplier's bill is recorded in */ branchId: string; /** may pay an expense from a box; may type a rate */ may: { pay: boolean; rate: boolean } };
export type Recorded = { answer: NewExpenseAnswer; account: ImportAccount };
export type Fields = {
  accountId: string; pay: "cash" | "supplier"; boxId: string; supplierId: string; amount: string; withTax: boolean; /** null: filled from the company's tax */ tax: string | null; rate: string; date: string; reference: string;
  paperDate: string; due: DueDateState; description: string; image: { path: string; name: string } | null;
};
type View = { f: Fields; form: NewExpenseForm };
type Ask = ReturnType<typeof useNegativeCash>["ask"];
const PLACES: Record<string, (r: NewExpenseAnswer) => string> = { voucher: (r) => `accounting/vouchers/${r.document.id}`, purchase_expense: (r) => `purchases/expenses/${r.document.id}` };
/** The document of an answer, for a note: its number and its page. */
export const docOf = (companyId: string, r: NewExpenseAnswer) => ({ id: r.document.id, label: r.document.number, href: carryBranch(`/${companyId}/${PLACES[r.document.type](r)}`, window.location.search) });

/** What is on the form, its press and its answer. `onRecorded`: it stands now. */
function useNewExpense(at: NewExpensePlace, requests: ClaimRequests, ask: Ask, onRecorded: (r: Recorded) => void) {
  const t = useTranslations("purchases.newExpense");
  const tr = useTranslations("purchases.newExpense.errors");
  const te = useTranslations("errors");
  const notify = useNotify();
  const was = requests.kept?.view as View | undefined;
  const [form, setForm] = useState<NewExpenseForm | null>(was?.form ?? null);
  const [failed, setFailed] = useState(false);
  const [f, setF] = useState<Fields>(was?.f ?? { accountId: "", pay: at.may.pay ? "cash" : "supplier", boxId: "", supplierId: "", amount: "", withTax: false, tax: null, rate: "", date: "", reference: "", paperDate: "", due: AUTO_DUE, description: "", image: null });
  const [errors, setErrors] = useErrorState<NewExpenseErrors>(NO_NEW_EXPENSE_ERRORS);
  const { companyId } = at;
  const read = useCallback(async () => {
    const res = await newExpenseFormAction({ companyId }).catch(() => undefined);
    setFailed(!res?.ok);
    if (res?.ok) setForm(res.data);
  }, [companyId]);
  const ready = form !== null;
  useEffect(() => { if (!ready) void Promise.resolve().then(read); }, [ready, read]);
  const patch = (p: Partial<Fields>) => { if (errors !== NO_NEW_EXPENSE_ERRORS) setErrors(NO_NEW_EXPENSE_ERRORS); setF((x) => ({ ...x, ...p })); };

  const account = form?.accounts.find((a) => a.id === f.accountId) ?? null, supplier = form?.suppliers.find((s) => s.id === f.supplierId) ?? null;
  const box = form?.boxes.find((b) => b.id === f.boxId) ?? null;
  const currency = (f.pay === "cash" ? box : supplier)?.currency ?? "SDG";
  const taxed = f.pay === "supplier" && f.withTax && !account?.customs;
  const tax = taxed ? f.tax ?? filledTax(f.amount, form?.taxPercent ?? null) : "";

  async function press() {
    if (!form) return;
    setErrors(NO_NEW_EXPENSE_ERRORS);
    if (!requests.lost) {
      const need = (key: string, ok: boolean) => (ok ? {} : { [key]: t(`need.${key}`) });
      const sums = expenseSums(f.amount, tax), due = f.pay === "supplier" ? dueDateProblem(f.due, dueFrom(f.paperDate, f.date), form.today) : null;
      const fields = { ...need("account_id", !!account), ...(f.pay === "cash" ? need("cash_account_id", !!box) : need("supplier_id", !!supplier)), ...need("amount", sums.amount !== null),
        ...(taxed ? (sums.tax === null ? need("tax_amount", false) : sums.amount !== null && sums.tax >= sums.amount ? { tax_amount: tr("tax_amount.exceeds_amount") } : {}) : {}),
        ...(due ? { due_date: due === "before" ? tr("due_date.before_bill_date", { bill_date: day(dueFrom(f.paperDate, f.date) || form.today) }) : tr(due === "tooFar" ? "due_date.too_far" : "due_date.invalid") } : {}) };
      if (Object.keys(fields).length > 0) return setErrors({ ...NO_NEW_EXPENSE_ERRORS, fields });
    }
    const sent = await requests.send((requestId) => expenseBody({ ...at, requestId, f, currency, tax }), { f, form } satisfies View, ask(postImportExpenseAction) as (b: object) => Promise<ActionResult<unknown>>);
    if (!sent || sent.said) return;
    const { res, stale } = sent;
    if (!res?.ok) return setErrors(stale ? { ...NO_NEW_EXPENSE_ERRORS, form: te("staleVersion") } : !res || res.code === "UNKNOWN" ? { ...NO_NEW_EXPENSE_ERRORS, form: t("lost") } : newExpenseErrorsOf(tr, te, res));
    const answer = res.data as NewExpenseAnswer;
    if (answer.document.status === "cancelled") return setErrors({ ...NO_NEW_EXPENSE_ERRORS, form: t("cancelledSince", { number: answer.document.number }) });
    notify.warnings(res.warnings.map((w) => (w.code === "REFERENCE_REPEATED" ? t("repeated", { number: String((w as { number?: unknown }).number ?? (w.detail as { number?: unknown } | undefined)?.number ?? "") }) : w.code === "RATE_STALE" ? t("rateStale") : t("check"))), docOf(companyId, answer), { op: "expense" });
    onRecorded({ answer, account: (was?.form ?? form).accounts.find((a) => a.id === (was?.f ?? f).accountId)! });
  }
  return { form, failed, read, f, patch, account, supplier, box, currency, taxed, tax, errors, setErrors, press, pending: requests.pending, lost: requests.lost };
}
type Model = ReturnType<typeof useNewExpense>;

function NewExpenseFields({ at, m }: { at: NewExpensePlace; m: Model }) {
  const t = useTranslations("purchases.newExpense");
  const ti = useTranslations("purchases.invoice");
  const tp = useTranslations("purchases.pay");
  const ui = useUiMessages();
  const en = useLocale() === "en";
  const { form, f, patch, account, supplier, currency, taxed, tax, errors, lost } = m;
  const [upload, setUpload] = useState<"" | "uploading" | { problem: string }>("");
  if (!form) return m.failed ? <Alert tone="warning" action={<Button onClick={() => void m.read()}>{t("again")}</Button>}>{t("notRead")}</Alert> : <Text variant="meta">{t("reading")}</Text>;
  const e = errors.fields, sums = expenseSums(f.amount, tax), terms = supplier?.termsDays ?? null, hint = dueHint(dueDateMode(f.due), terms);
  async function attach(file: File) {
    const problem = attachmentProblem(file);
    if (problem) return setUpload({ problem: tp(problem === "size" ? "imageTooBig" : "imageType") });
    setUpload("uploading");
    const fd = new FormData();
    fd.set("companyId", at.companyId);
    fd.set("file", file);
    const res = await uploadPaymentAttachmentAction(fd).catch(() => null);
    setUpload(res?.ok ? "" : { problem: tp("imageFailed") });
    if (res?.ok) patch({ image: { path: res.data.path, name: file.name } });
  }
  const withCurrency = (name: string, c: string) => (c === "USD" ? `${name} (USD)` : name);
  return (
    <Stack>
      {lost && errors.form !== t("lost") ? <Alert tone="warning">{t("lost")}</Alert> : null}
      <Select label={t("kind")} value={f.accountId} disabled={lost} error={e.account_id} onChange={(x) => patch({ accountId: x.target.value })}
        options={[{ value: "", label: t("kindChoose") }, ...form.accounts.map((a) => ({ value: a.id, label: en && a.nameEn ? a.nameEn : a.nameAr }))]} />
      <RadioGroup legend={t("how")} name="new-expense-pay" value={f.pay} disabled={lost} onChange={(v) => patch({ pay: v as Fields["pay"] })}
        options={[...(at.may.pay ? [{ value: "cash", label: t("fromBox") }] : []), { value: "supplier", label: t("onSupplier") }]} />
      {f.pay === "cash" ? (
        <Select label={t("box")} value={f.boxId} disabled={lost} error={e.cash_account_id} onChange={(x) => patch({ boxId: x.target.value })}
          options={[{ value: "", label: t("boxChoose") }, ...[...form.boxes].sort((a, b) => Number(b.branchId === at.branchId) - Number(a.branchId === at.branchId)).map((b) => ({ value: b.id, label: withCurrency(b.name, b.currency) }))]} />
      ) : (
        <SearchSelect label={t("supplier")} value={f.supplierId} disabled={lost} error={e.supplier_id} onChange={(v) => patch({ supplierId: v })} messages={ui.select} options={form.suppliers.map((s) => ({ value: s.id, label: withCurrency(s.name, s.currency) }))} />
      )}
      <TextInput label={t(f.pay === "cash" ? "amountPaid" : "amountBeforeTax", { currency })} value={f.amount} disabled={lost} inputMode="decimal" dir="ltr" autoComplete="off" error={e.amount} onChange={(x) => patch({ amount: x.target.value })} />
      {f.pay === "cash" ? null : account?.customs ? <Text variant="meta">{t("customsTax")}</Text> : (
        <>
          <Checkbox label={t("withTax")} checked={f.withTax} disabled={lost} onChange={(x) => patch({ withTax: x.target.checked, tax: null })} />
          {taxed ? <TextInput label={t("tax", { currency })} value={tax} disabled={lost} inputMode="decimal" dir="ltr" autoComplete="off" hint={t("taxHint")} error={e.tax_amount} onChange={(x) => patch({ tax: x.target.value })} /> : null}
        </>
      )}
      {e.tax_amount && !taxed ? <ErrorAlert error={e.tax_amount} /> : null}
      {currency === "USD" ? (at.may.rate
        ? <TextInput label={t("rate")} value={f.rate} disabled={lost} inputMode="decimal" dir="ltr" autoComplete="off" placeholder={t("rateOfDay")} hint={form.usdRate ? t("rateHint", { rate: form.usdRate.replace(/\.?0+$/, "") }) : t("rateNone")} error={e.exchange_rate} onChange={(x) => patch({ rate: x.target.value })} />
        : <><Text variant="meta">{t("rateWho")}</Text><ErrorAlert error={e.exchange_rate} /></>) : null}
      <DateInput label={t("date")} value={f.date} disabled={lost} messages={ui.date} hint={t("dateHint")} error={e.expense_date} onChange={(v) => patch({ date: v })} />
      {errors.firstOpen ? <Row><Button onClick={() => patch({ date: errors.firstOpen! })}>{t("useDay", { date: day(errors.firstOpen) })}</Button></Row> : null}
      {f.pay === "cash" ? null : (
        <>
          <Row>
            <TextInput label={ti("supplierInvoiceNo")} value={f.reference} disabled={lost} maxLength={60} dir="ltr" autoComplete="off" error={e.reference} onChange={(x) => patch({ reference: x.target.value })} />
            <DateInput label={ti("supplierInvoiceDate")} value={f.paperDate} disabled={lost} messages={ui.date} hint={t("paperDateHint")} error={e.document_date} onChange={(v) => patch({ paperDate: v })} />
          </Row>
          <Row>
            <DateInput label={ti("dueDate")} value={shownDueDate(f.due, dueFrom(f.paperDate, f.date), form.today, terms)} disabled={lost} messages={ui.date} error={e.due_date} onChange={(v) => patch({ due: editDueDate(v) })}
              hint={hint === "chosen" ? ti("dueDateChosen") : f.paperDate ? (hint === "days" ? ti("dueDateAutoSupplier", { days: terms ?? 0 }) : ti(hint === "zero" ? "dueDateAutoSupplierZero" : "dueDateAutoSupplierDay"))
                : hint === "zero" ? ti("dueDateAutoZero") : hint === "noTerms" ? ti("dueDateAutoNoTerms") : ti("dueDateAuto", { days: terms ?? 0 })} />
            {f.due.touched && !lost ? <Button variant="ghost" icon="undo" onClick={() => patch({ due: AUTO_DUE })}>{ti("dueDateReset")}</Button> : null}
          </Row>
        </>
      )}
      <TextInput label={t("description")} value={f.description} disabled={lost} maxLength={300} hint={t("descriptionHint")} error={e.description} onChange={(x) => patch({ description: x.target.value })} />
      <FileInput messages={ui.file} label={t("image")} buttonLabel={tp("imageButton")} accept={ATTACHMENT_TYPES.join(",")} loadingHint={tp("imageLoading")} acceptHint={tp("imageHint")} statusTestId="new-expense-image" disabled={lost || upload === "uploading"}
        onFile={(file) => void attach(file)} statusText={upload === "uploading" ? tp("imageUploading") : upload !== "" ? upload.problem : f.image ? tp("imageReady", { name: f.image.name }) : ""} />
      {f.pay === "supplier" && sums.amount !== null && (!taxed || sums.tax !== null) ? <Text testId="new-expense-totals">{t("totals", { total: money(sums.total, currency), tax: money(sums.taxText, currency), amount: money(sums.amountText, currency) })}</Text> : null}
    </Stack>
  );
}

/** In the distribution window: it is recorded at once, and joins the distribution. Its buttons are not the window's: that one waits until this part is closed. */
export function NewExpensePanel({ at, requests, ask, onRecorded, onClose }: { at: NewExpensePlace; requests: ClaimRequests; /** the question of a box below zero; its dialog is beside the window */ ask: Ask; onRecorded: (r: Recorded) => void; onClose: () => void }) {
  const t = useTranslations("purchases.newExpense");
  const m = useNewExpense(at, requests, ask, onRecorded);
  return (
    <section aria-label={t("title")} data-testid="new-expense">
      <Stack>
        <Heading>{t("title")}</Heading>
        <ErrorAlert error={m.errors.form} refusal={m.errors.refusal} />
        <RecordedBefore answer={requests.earlier} />
        <NewExpenseFields at={at} m={m} />
        <Row>
          <Button variant="primary" pending={m.pending} pendingLabel={t("posting")} disabled={!m.form} onClick={() => void m.press()}>{t("submitAdd")}</Button>
          <Button disabled={m.pending} onClick={onClose}>{t("closePart")}</Button>
        </Row>
        <Text variant="meta">{t("windowWaits")}</Text>
      </Stack>
    </section>
  );
}

/** From the report: recorded, and distributed later. */
export function NewExpenseDialog({ at, requests, open, onClose, onAfresh, onDone }: { at: NewExpensePlace; requests: ClaimRequests; open: boolean; onClose: () => void; onAfresh: () => void; onDone: () => void }) {
  const t = useTranslations("purchases.newExpense");
  const ui = useUiMessages();
  const notify = useNotify();
  const cash = useNegativeCash();
  const m = useNewExpense(at, requests, cash.ask, ({ answer }) => {
    onClose();
    const number = answer.document.number;
    notify.success(`${t("recordedOnly", { number })}${answer.currency === "USD" ? ` ${t("atRate", { rate: String(answer.exchange_rate) })}` : ""}`, { doc: docOf(at.companyId, answer), testId: "new-expense-saved" });
    onAfresh();
    onDone();
  });
  return (
    <>
      <FormDialog open={open} wide title={t("title")} description={t("dialogIntro")} onClose={onClose} onSubmit={(e: FormEvent) => { e.preventDefault(); void m.press(); }} pending={m.pending} stall={{ message: ui.stalled }}
        error={m.errors.form} refusal={m.errors.refusal} submitLabel={t("submit")} cancelLabel={t("back")} submitDisabled={!m.form}>
        <RecordedBefore answer={requests.earlier} />
        <NewExpenseFields at={at} m={m} />
      </FormDialog>
      {cash.dialog}
    </>
  );
}
