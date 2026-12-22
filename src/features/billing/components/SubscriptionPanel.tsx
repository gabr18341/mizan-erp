"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useMemo, useState } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Amount } from "@/components/ui/Amount";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { FactGrid } from "@/components/ui/FactGrid";
import { Field } from "@/components/ui/Field";
import { DataTable } from "@/components/ui/DataTable";
import type { Column } from "@/components/ui/DataTable";
import { FileInput } from "@/components/ui/FileInput";
import { Form } from "@/components/ui/Form";
import { RadioGroup } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, Text } from "@/components/ui/text";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { isoToDisplay } from "@/lib/date/dates";
import { parseAmountInput } from "@/lib/money/parse";
import { whatsappLink } from "@/lib/whatsapp";
import { submitSubscriptionRequestAction, uploadSubscriptionReceiptAction } from "../actions";
import { addOnsOffered, priceOf } from "../price-model";
import type { Period } from "../price-model";
import { changeOpensOn, quoteOf } from "../proration";
import type { Quote } from "../proration";
import { QuoteFacts } from "./QuoteFacts";
import { RECEIPT_TYPES, receiptProblem } from "../receipt-file";
import type { CreditMovement, RequestRow, SubscriptionOverview } from "../types";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";

const money = (n: number) => n.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const day = (iso: string | null) => (iso ? isoToDisplay(iso.slice(0, 10)) : "—");
const TONE = { pending: "draft", approved: "posted", rejected: "cancelled" } as const;

type Upload = { state: "none" } | { state: "uploading" } | { state: "ready"; path: string } | { state: "error"; message: string };

/**
 * «الاشتراك» (owner decision 3): where the company stands, the price of a plan with its add-ons, how to pay and the transfer's details. One
 * request at a time: while one is pending the form is replaced by its state and the WhatsApp button. The server recomputes and freezes
 * the price; this page only shows it.
 */
export function SubscriptionPanel({ companyId, data, today }: { companyId: string; data: SubscriptionOverview; today: string }) {
  const keepBranch = useKeepBranch();
  const t = useTranslations("billing");
  const ui = useUiMessages();
  const router = useRouter();
  const { company, usage, plans, methods } = data;
  const pending = data.requests.find((r) => r.status === "pending") ?? null;
  const [planCode, setPlanCode] = useState(company.planCode && plans.some((p) => p.code === company.planCode) ? company.planCode : plans[0]?.code ?? "");
  const [period, setPeriod] = useState<Period>("month");
  const [extraBranches, setExtraBranches] = useState(company.extraBranches);
  const [extraUsers, setExtraUsers] = useState(company.extraUsers);
  const [amount, setAmount] = useState<string | null>(null);
  const [upload, setUpload] = useState<Upload>({ state: "none" });
  const request = useDocumentRequestId();
  const [sent, setSent] = useState<{ number: string } | null>(null);
  const form = useActionForm(submitSubscriptionRequestAction);

  const plan = plans.find((p) => p.code === planCode) ?? null;
  const offered = plan ? addOnsOffered(plan) : { branches: false, users: false };
  const eb = offered.branches ? extraBranches : 0;
  const eu = offered.users ? extraUsers : 0;
  // T005 Task 10c: other terms inside the paid period are a change on the current basis (month|year); the same terms are a renewal
  const current = data.current;
  const isChange = !!current && !!plan && (current.planCode !== plan.code || current.extraBranches !== eb || current.extraUsers !== eu);
  const effPeriod: Period = isChange && current ? current.period : period;
  const price = useMemo(() => (plan ? priceOf(plan, effPeriod, eb, eu) : null), [plan, effPeriod, eb, eu]);
  const creditBalance = plan ? data.credit.balances.find((b) => b.currency === plan.currency)?.balance ?? 0 : 0;
  const quote: Quote | null = useMemo(() => (plan && price ? quoteOf({
    current, queued: data.currentQueued, creditBalance, now: Date.parse(data.now),
    terms: { planCode: plan.code, extraBranches: eb, extraUsers: eu, period: effPeriod, currency: plan.currency, periodPrice: price.total },
  }) : null), [plan, price, current, data.currentQueued, data.now, creditBalance, eb, eu, effPeriod]);
  const nothingDue = quote !== null && quote.amountDue === 0;
  const limit = (n: number | null) => (n === null ? t("unlimited") : String(n));

  async function onFile(file: File) {
    const why = receiptProblem(file);
    if (why) return setUpload({ state: "error", message: t(why === "type" ? "receiptType" : "receiptSize") });
    setUpload({ state: "uploading" });
    const fd = new FormData();
    fd.set("companyId", companyId);
    fd.set("file", file);
    try {
      const res = await uploadSubscriptionReceiptAction(fd);
      setUpload(res.ok ? { state: "ready", path: res.data.path } : { state: "error", message: t("receiptFailed") });
    } catch {
      setUpload({ state: "error", message: t("receiptFailed") });
    }
  }

  // final fix wave B3: the amount and the counts are typed text read by the shared parser (Arabic-Indic digits, separators); a figure it
  // refuses is NaN, which the action's schema answers as that field's error
  const amountOf = (raw: string) => { const p = parseAmountInput(raw); return p === null ? Number.NaN : Number(p); };
  const countOf = (raw: string, max: number) => { const n = Math.trunc(amountOf(raw)); return Number.isFinite(n) ? Math.max(0, Math.min(max, n)) : 0; };

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!plan || !price || !quote) return;
    const base = { companyId, planCode: plan.code, period: effPeriod, extraBranches: eb, extraUsers: eu };
    let payment = {};
    if (!nothingDue) {
      if (upload.state !== "ready") return setUpload({ state: "error", message: t("receiptRequired") });
      const fd = new FormData(e.currentTarget);
      payment = {
        paymentMethodId: String(fd.get("paymentMethodId") ?? ""), transactionNo: String(fd.get("transactionNo") ?? ""),
        transferDate: String(fd.get("transferDate") ?? ""), amount: amountOf(String(fd.get("amount") ?? "")), receiptPath: upload.path,
      };
    }
    const res = await form.submit({ ...base, ...payment, requestId: request.get() });
    // an earlier press is a request already, with other terms: the page read again shows it waiting
    if (request.refused(res)) router.refresh();
    if (res?.ok) {
      setSent({ number: String((res.data as { number?: string } | null)?.number ?? "") });
      request.reset();
      router.refresh();
    }
  }

  // fix round 1 (m2): no platform number = no button (an empty wa.me would ask the owner whom to write to)
  const waFor = (r: Pick<RequestRow, "number" | "transactionNo">) => !data.whatsappNumber ? null :
    whatsappLink(data.whatsappNumber, t("whatsappText", { number: r.number, company: company.name, reference: company.referenceCode, tx: r.transactionNo ?? "—" }));
  const shown = pending ?? null;

  const planLabel = (code: string) => plans.find((p) => p.code === code)?.name ?? code;
  const columns: Column<RequestRow>[] = [
    { key: "number", header: t("columns.number"), kind: "name", cell: (r) => <bdi dir="ltr">{r.number}</bdi> },
    { key: "date", header: t("columns.date"), kind: "num", cell: (r) => day(r.createdAt) },
    { key: "plan", header: t("columns.plan"), cell: (r) => `${planLabel(r.planCode)} · ${t(r.period)}${r.mode === "change" ? ` · ${t("calc.changeShort")}` : ""}` },
    { key: "amount", header: t("columns.amount"), kind: "num", cell: (r) => <Amount value={money(r.amountPaid)} currency={r.currency} /> },
    { key: "status", header: t("columns.status"), cell: (r) => <StatusBadge tone={TONE[r.status]}>{t(`status.${r.status}`)}</StatusBadge> },
    { key: "details", header: t("columns.details"), cell: (r) => (
      r.status === "rejected" && r.rejectReason ? <Text as="span">{t("rejectedBecause", { reason: r.rejectReason })}</Text>
        : r.status === "approved" ? <Button href={keepBranch(`/${companyId}/settings/subscription/receipt/${r.id}`)} icon="receipt">{t("receiptLink")}</Button>
        : null) },
  ];

  return (
    <Stack gap="lg">
      <Card>
        <Stack>
          <Heading>{t("current")}</Heading>
          <FactGrid columns={4} items={[
            { label: t("plan"), value: company.planCode ? planLabel(company.planCode) : company.state === "trial" ? t("noPlan") : t("noPlanEnded") },
            { label: t("state"), value: <span data-testid="subscription-state">{t(`states.${company.state}`)}</span>, tone: company.state === "active" || company.state === "trial" ? "good" : "warn" },
            { label: t("endsAt"), value: day(company.endsAt) },
            { label: t("writeUntil"), value: day(company.writeUntil) },
          ]} />
          <Text>{t("usageBranches", { used: usage.branches, max: limit(company.maxBranches) })} · {t("usageUsers", { used: usage.users, max: limit(company.maxUsers) })}</Text>
          {data.credit.balances.filter((b) => b.balance !== 0).map((b) => (
            <Text key={b.currency}><span data-testid="credit-balance">{t("credit.balance")}: <Amount value={money(b.balance)} currency={b.currency} /></span></Text>
          ))}
        </Stack>
      </Card>

      {sent ? <Alert tone="success">{t("sent", { number: sent.number })}</Alert> : null}

      <RecordedBefore answer={request.earlier} />
      {shown ? (
        <Card>
          <Stack>
            <Alert tone="info"><span data-testid="pending-request">{t("pending", { number: shown.number })}</span></Alert>
            {waFor(shown) ? <Link href={waFor(shown)!} newTab tap>{t("whatsapp")}</Link> : null}
          </Stack>
        </Card>
      ) : (
        <Card>
          <Form onSubmit={(e) => void onSubmit(e)}>
            <Heading>{t("renew")}</Heading>
            <RadioGroup legend={t("choosePlan")} name="plan" value={planCode} onChange={setPlanCode}
              options={plans.map((p) => ({ value: p.code, label: p.name }))} />
            {plan ? (
              <Text variant="meta">
                {t("planLimits", { branches: plan.maxBranches, users: plan.maxUsers ?? 0, unlimited: plan.maxUsers === null ? "yes" : "no" })} · {t("planPrice", {
                  price: `${money(plan.priceMonthly)} ${plan.currency}`, yearly: `${money(plan.priceYearly ?? plan.priceMonthly * 12)} ${plan.currency}` })}
              </Text>
            ) : null}
            <RadioGroup legend={t("period")} name="period" value={effPeriod} onChange={(v) => setPeriod(v === "year" ? "year" : "month")}
              disabled={isChange} options={[{ value: "month", label: t("month") }, { value: "year", label: t("year") }]} />
            {isChange && current ? <Text variant="meta">{t("calc.changeNote", { end: day(current.periodEnd), period: t(current.period) })}</Text> : null}
            <Row>
              <Field label={t("extraBranches")} name="extraBranches" dir="ltr" inputMode="numeric"
                value={offered.branches ? extraBranches : 0} disabled={!offered.branches} error={form.fields.extraBranches}
                hint={offered.branches && plan ? t("extraHint", { price: `${money(plan.extraBranchMonthly ?? 0)} ${plan.currency}` }) : t("notOffered")}
                onChange={(e) => setExtraBranches(countOf(e.target.value, 100))} />
              <Field label={t("extraUsers")} name="extraUsers" dir="ltr" inputMode="numeric"
                value={offered.users ? extraUsers : 0} disabled={!offered.users} error={form.fields.extraUsers}
                hint={offered.users && plan ? t("extraHint", { price: `${money(plan.extraUserMonthly ?? 0)} ${plan.currency}` }) : t("notOffered")}
                onChange={(e) => setExtraUsers(countOf(e.target.value, 500))} />
            </Row>
            {plan && price && quote ? (
              <Stack aria-live="polite">
                <FactGrid columns={3} items={[
                  { label: t("base"), value: <Amount value={money(price.base)} currency={plan.currency} /> },
                  { label: t("addOns"), value: <Amount value={money(price.addOns)} currency={plan.currency} /> },
                  { label: t("calc.periodPrice"), value: <Amount value={money(price.total)} currency={plan.currency} /> },
                ]} />
                <QuoteFacts quote={quote} currency={plan.currency} />
                {quote.problem ? <Alert tone="warning"><span data-testid="quote-problem">{t(`calc.problem.${quote.problem}`, { date: day(current ? changeOpensOn(current) : null) })}</span></Alert> : null}
                <Text variant="meta">{t("granted", { branches: price.maxBranches, users: price.maxUsers ?? 0, unlimited: price.maxUsers === null ? "yes" : "no" })}</Text>
              </Stack>
            ) : null}

            {nothingDue ? <Alert tone="info"><span data-testid="nothing-due">{t("calc.nothingDue")}</span></Alert> : (<>
            <Heading>{t("howToPay")}</Heading>
            {methods.length === 0 ? <Alert tone="warning">{t("noMethods")}</Alert> : methods.map((m) => (
              <Card key={m.id} tone="ice">
                <Stack>
                  <FactGrid columns={3} items={[
                    { label: t("bank"), value: m.bankName ?? m.nameAr },
                    { label: t("holder"), value: m.accountHolder ?? "—" },
                    { label: t("account"), value: <bdi dir="ltr">{m.accountNumber ?? "—"}</bdi> },
                  ]} />
                  {m.instructionsAr ? <Text>{m.instructionsAr}</Text> : null}
                </Stack>
              </Card>
            ))}
            <Alert tone="info">{t("reference")}: <strong><bdi dir="ltr" data-testid="subscription-reference">{company.referenceCode}</bdi></strong></Alert>

            <Heading>{t("payForm")}</Heading>
            <ErrorAlert error={request.earlier ? null : form.error} refusal={form.refusal} />
            <Field label={t("method")} as="select" name="paymentMethodId" required error={form.fields.paymentMethodId}>
              {methods.map((m) => <option key={m.id} value={m.id}>{m.nameAr}</option>)}
            </Field>
            <Field label={t("transactionNo")} name="transactionNo" required maxLength={100} dir="ltr" hint={t("transactionHint")} error={form.fields.transactionNo} />
            <Field label={t("transferDate")} name="transferDate" type="date" required defaultValue={today} max={today} dir="ltr" error={form.fields.transferDate} />
            <Field label={t("amount")} name="amount" required dir="ltr" inputMode="decimal"
              value={amount ?? (quote ? quote.amountDue.toFixed(2) : "")} onChange={(e) => setAmount(e.target.value)} error={form.fields.amount} />
            <FileInput messages={ui.file} label={t("receipt")} buttonLabel={t("receiptButton")} loadingHint={t("receiptLoading")} accept={RECEIPT_TYPES.join(",")}
              statusTestId="receipt-status" disabled={upload.state === "uploading"} onFile={(f) => void onFile(f)}
              statusText={upload.state === "ready" ? t("receiptReady") : upload.state === "uploading" ? t("receiptUploading") : upload.state === "error" ? upload.message : t("receiptNone")} />
            {form.fields.receiptPath ? <Alert tone="error">{form.fields.receiptPath}</Alert> : null}
            </>)}
            {nothingDue ? <ErrorAlert error={form.error} refusal={form.refusal} /> : null}
            <Row>
              <Button variant="primary" type="submit" pending={form.pending} pendingLabel={t("submitting")}
                disabled={!plan || !!quote?.problem || (!nothingDue && (methods.length === 0 || upload.state === "uploading"))}>{t("submit")}</Button>
            </Row>
          </Form>
        </Card>
      )}

      {data.credit.movements.length > 0 ? (
        <Card>
          <Stack>
            <Heading>{t("credit.title")}</Heading>
            <DataTable label={t("credit.title")} rows={data.credit.movements} rowKey={(m) => m.id} columns={creditColumns(t)} />
          </Stack>
        </Card>
      ) : null}

      <Card>
        <Stack>
          <Heading>{t("history")}</Heading>
          {data.requests.length === 0 ? <Text>{t("noHistory")}</Text> : (
            <DataTable label={t("history")} columns={columns} rows={data.requests} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `request-${r.number}` })} />
          )}
        </Stack>
      </Card>
    </Stack>
  );
}

type T = ReturnType<typeof useTranslations<"billing">>;

const creditColumns = (t: T): Column<CreditMovement>[] => [
  { key: "date", header: t("columns.date"), kind: "num", cell: (m) => day(m.createdAt) },
  { key: "request", header: t("columns.number"), cell: (m) => <bdi dir="ltr">{m.requestNumber}</bdi> },
  { key: "reason", header: t("credit.reason"), cell: (m) => t(`credit.reasons.${m.reason}`) },
  { key: "amount", header: t("columns.amount"), kind: "num", cell: (m) => <Amount value={money(m.amount)} currency={m.currency} /> },
];
