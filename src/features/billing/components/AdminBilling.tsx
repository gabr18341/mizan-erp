"use client";

import { Pair } from "@/components/ui/Pair";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent, ReactNode } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Amount } from "@/components/ui/Amount";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { FactGrid } from "@/components/ui/FactGrid";
import { Field } from "@/components/ui/Field";
import { DataTable } from "@/components/ui/DataTable";
import { FormDialog } from "@/components/ui/dialogs";
import { Disclosure } from "@/components/ui/Disclosure";
import { Form } from "@/components/ui/Form";
import { Checkbox } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, Text } from "@/components/ui/text";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { isoToDisplay } from "@/lib/date/dates";
import { parseAmountInput } from "@/lib/money/parse";
import { byName, useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import {
  approveSubscriptionRequestAction, rejectSubscriptionRequestAction, setPlatformSettingsAction, upsertPaymentMethodAction, upsertPlanAction,
} from "../actions";
import type { AdminMethod, AdminPlan, AdminRequest, CompanyCredit } from "../types";
import { QuoteFacts } from "./QuoteFacts";
import { ReceiptImageLink } from "./ReceiptImageLink";

const money = (n: number) => n.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const day = (iso: string | null) => (iso ? isoToDisplay(iso.slice(0, 10)) : "—");
const TONE = { pending: "draft", approved: "posted", rejected: "cancelled" } as const;
// final fix wave B3: typed figures (Arabic-Indic digits, thousands separators) through the shared parser; what it refuses is NaN, which the
// action's schema answers as that field's error
const numOf = (v: FormDataEntryValue | null) => { const p = parseAmountInput(String(v ?? "")); return p === null ? Number.NaN : Number(p); };
const numOrNull = (v: FormDataEntryValue | null) => (v === null || String(v).trim() === "" ? null : numOf(v));
const textOrNull = (v: FormDataEntryValue | null) => (v === null || String(v).trim() === "" ? null : String(v).trim());

/**
 * The requests queue (owner decision 5): what decides first (the plan, what is due now, what was paid and its transaction), the whole calculation
 * behind «details». Approve activates the period and issues the receipt, reject asks for a reason; each asks in a dialog that names the request.
 */
export function AdminRequests({ items, empty }: { items: AdminRequest[]; /** what stands when there is none */ empty: ReactNode }) {
  const t = useTranslations("billing");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const approve = useActionForm(approveSubscriptionRequestAction);
  const reject = useActionForm(rejectSubscriptionRequestAction);
  /** The dialog on the screen, with its request: a page read again may no longer list it, and the dialog stays with what it says until it is closed.
   * `tried`: this dialog was sent, so what the action has to say is about it and not about the request before; `sent`: and has no answer */
  const [open, setOpen] = useState<{ r: AdminRequest; kind: "approve" | "reject"; tried: boolean; sent?: boolean } | null>(null);
  const [moved, setMoved] = useState<{ number: string; text: string } | null>(null);

  /** Refused (a colleague may have decided it) or not answered: the page is read again now, not under the dialog, since a read that failed would take
   * it, and what it says, away. What got no answer may have been done: he is told. */
  const close = () => {
    if (open?.sent) notify.warning(c("notes.noAnswer"), byName(String(open.r.number)), { op: "before" });
    if (open?.tried) refresh();
    setOpen(null);
  };
  /** Refused: answered, and the dialog keeps what it says. */
  const refused = (r: AdminRequest) => setOpen((o) => (o?.r.id === r.id ? { ...o, sent: false } : o));
  const form = open?.kind === "reject" ? reject : approve;

  async function onDecide(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!open) return;
    const { r, kind } = open;
    const fd = new FormData(e.currentTarget);
    setOpen({ ...open, tried: true, sent: true });
    if (kind === "approve") {
      const res = await approve.submit({ requestId: r.id, note: textOrNull(fd.get("note")) });
      if (res && !res.ok) refused(r);
      if (!res?.ok) return;
      const d = res.data as { receipt_number?: string; amount_due?: number; submitted_due?: number };
      // T005 Task 10c: the approval recomputes; say so when the due moved since the owner sent it
      const changed = d.amount_due !== undefined && d.submitted_due !== undefined && Number(d.amount_due) !== Number(d.submitted_due);
      notify.success(t("admin.approved", { number: r.number, receipt: String(d.receipt_number ?? "") }));
      // to be checked with what was paid, so it stays on the page and not only in a note that goes
      setMoved(changed ? { number: String(r.number), text: t("admin.dueMoved", { submitted: money(Number(d.submitted_due)), due: money(Number(d.amount_due)), currency: r.currency }) } : null);
    } else {
      const res = await reject.submit({ requestId: r.id, reason: String(fd.get("reason") ?? "") });
      if (res && !res.ok) refused(r);
      if (!res?.ok) return;
      notify.success(t("admin.rejected"));
    }
    setOpen((o) => (o?.r.id === r.id ? null : o));
    refresh();
  }

  return (
    <Stack>
      {moved ? <Alert tone="warning"><span data-testid="due-moved"><bdi>{moved.number}</bdi>: {moved.text}</span></Alert> : null}
      {items.length === 0 ? empty : items.map((r) => {
        // T005 Task 10c: the calculation the admin acts on - the approved one, or what approving now gives, else the submitted one
        const shownQuote = r.approvedQuote ?? r.quoteNow ?? r.quote;
        // fix round 1 (m3): a stale request has no meaningful "due now" (approval will be refused): say that instead
        const due = r.staleNow ? null : (r.approvedQuote ?? r.quoteNow)?.amountDue ?? null;
        const differs = !r.staleNow && r.amountPaid < (due ?? r.total);
        return (
          <Card key={r.id} data-testid={`request-${r.number}`}>
            <Stack>
              <Row>
                <strong><bdi dir="ltr">{r.number}</bdi></strong>
                <StatusBadge tone={TONE[r.status]}>{t(`status.${r.status}`)}</StatusBadge>
                <Text as="span">{r.companyName} · <bdi dir="ltr">{r.referenceCode}</bdi></Text>
                <Text as="span" variant="meta"><bdi dir="ltr">{day(r.createdAt)}</bdi></Text>
              </Row>
              <FactGrid columns={4} items={[
                { label: t("plan"), value: `${r.planName} · ${t(r.period)}` },
                due !== null && due !== r.total
                  ? { label: r.status === "approved" ? t("admin.dueApproved") : t("admin.dueNow"), value: <span data-testid="due-now"><Amount value={money(due)} currency={r.currency} /></span>, tone: "warn", hint: t("admin.dueMovedHint") }
                  : { label: t("admin.computed"), value: <Amount value={money(r.total)} currency={r.currency} /> },
                { label: t("admin.paid"), value: <Amount value={money(r.amountPaid)} currency={r.currency} />, tone: differs ? "warn" : undefined, hint: differs ? t("admin.mismatch") : undefined },
                { label: t("method"), value: r.methodName ?? t("admin.noTransfer"), hint: r.transactionNo ? <bdi dir="ltr">{r.transactionNo}</bdi> : undefined },
              ]} />
              {r.staleNow ? <Alert tone="warning"><span data-testid="request-stale">{t("admin.staleNow")}</span></Alert> : null}
              {r.rejectReason ? <Text>{t("rejectedBecause", { reason: r.rejectReason })}</Text> : null}
              <Disclosure title={t("admin.details")}>
                <FactGrid columns={3} items={[
                  { label: t("addOns"), value: t("doc.addOnsText", { branches: r.extraBranches, users: r.extraUsers }) },
                  { label: t("calc.mode"), value: r.mode === "change" ? t("calc.changeOf", { base: r.baseNumber ?? "—" }) : t("calc.renew") },
                  { label: t("admin.computed"), value: <Amount value={money(r.total)} currency={r.currency} /> },
                  { label: t("credit.balance"), value: <Amount value={money(r.creditBalance)} currency={r.currency} /> },
                  { label: t("transferDate"), value: day(r.transferDate) },
                ]} />
                {shownQuote ? <QuoteFacts quote={shownQuote} currency={r.currency} /> : null}
              </Disclosure>
              <Row>
                {r.receiptPath ? <ReceiptImageLink path={r.receiptPath} /> : null}
                {r.status === "pending" ? (
                  <>
                    <Button variant="primary" disabled={settling} onClick={() => setOpen({ r, kind: "approve", tried: false })}>{t("admin.approve")}</Button>
                    <Button variant="danger" disabled={settling} onClick={() => setOpen({ r, kind: "reject", tried: false })}>{t("admin.reject")}</Button>
                  </>
                ) : null}
                {r.status === "approved" ? <Button href={`/admin/receipts/${r.id}`} icon="receipt">{t("admin.openReceipt")}</Button> : null}
              </Row>
            </Stack>
          </Card>
        );
      })}
      {open ? (
        <FormDialog key={`${open.r.id}-${open.kind}`} open title={`${t(`admin.${open.kind}`)}: ${open.r.number}`} tone={open.kind === "reject" ? "danger" : undefined} onClose={close}
          onSubmit={(e) => void onDecide(e)} pending={form.pending} stall={{ message: ui.stalled }} error={open.tried ? form.error : null} refusal={form.refusal}
          submitLabel={t(`admin.${open.kind}`)} cancelLabel={c("cancel")}>
          <Text>{open.r.companyName} · {open.r.planName} · {t(open.r.period)}</Text>
          {open.kind === "approve"
            ? <Field label={t("admin.note")} as="textarea" name="note" maxLength={500} />
            : <Field label={t("admin.reason")} as="textarea" name="reason" maxLength={500} required error={open.tried ? reject.fields.reason : undefined} />}
        </FormDialog>
      ) : null}
    </Stack>
  );
}

/**
 * T005 Task 10c: the company credits (decision L): the balance per company and currency with its last movements. A credit is earned by an
 * approved downgrade and used by the next approved request; the manual activate/extend above leaves it untouched.
 */
export function AdminCredits({ credits, truncated = false }: { credits: CompanyCredit[]; truncated?: boolean }) {
  const t = useTranslations("billing");
  return (
    <Stack aria-labelledby="credits-title">
      <Heading id="credits-title">{t("credit.adminTitle")}</Heading>
      {truncated ? <Text variant="meta">{t("credit.truncated", { count: credits.length })}</Text> : null}
      {credits.length === 0 ? <Text>{t("credit.none")}</Text> : (
        <DataTable label={t("credit.adminTitle")} rows={credits} rowKey={(x) => `${x.companyId}:${x.currency}`} columns={[
          { key: "company", header: t("doc.company"), kind: "name", cell: (x) => x.companyName },
          { key: "balance", header: t("credit.balance"), kind: "num", cell: (x) => <Amount value={money(x.balance)} currency={x.currency} /> },
          { key: "moves", header: t("credit.title"), cell: (x) => x.movements.map((m) => (
            <div key={`${m.requestNumber}:${m.reason}`}>{day(m.createdAt)} · <bdi dir="ltr">{m.requestNumber}</bdi> · {t(`credit.reasons.${m.reason}`)} · {money(m.amount)}</div>
          )) },
        ]} />
      )}
    </Stack>
  );
}

/** Plans and prices (owner decision 2): every price and limit is edited here; a request freezes the prices of its day. */
export function AdminPlans({ plans }: { plans: AdminPlan[] }) {
  const t = useTranslations("billing.admin");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const router = useRouter();
  const notify = useNotify();
  const once = useCreateOnce();
  const save = useActionForm(upsertPlanAction);
  const [editing, setEditing] = useState<string | null>(null);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const fd = new FormData(e.currentTarget);
    const input = {
      code: String(fd.get("code") ?? ""), name: String(fd.get("name") ?? ""), nameEn: textOrNull(fd.get("nameEn")),
      maxBranches: numOf(fd.get("maxBranches")), maxUsers: numOrNull(fd.get("maxUsers")), maxTerminals: numOrNull(fd.get("maxTerminals")),
      priceMonthly: numOf(fd.get("priceMonthly")), priceYearly: numOrNull(fd.get("priceYearly")),
      extraBranchMonthly: numOrNull(fd.get("extraBranchMonthly")), extraUserMonthly: numOrNull(fd.get("extraUserMonthly")),
      currency: (fd.get("currency") === "SDG" ? "SDG" : "USD") as "SDG" | "USD", isActive: fd.get("isActive") === "on", sort: numOrNull(fd.get("sort")) ?? 0,
    };
    const res = await save.submit(editing === "new" ? once.send(input) : input);
    if (editing === "new" && (once.refused(res) || !res)) router.refresh();
    if (res?.ok) { notify.saved(t("saved"), replayed(res), byName(input.name)); setEditing(null); router.refresh(); }
  }

  const p = editing === "new" ? null : plans.find((x) => x.code === editing) ?? null;
  return (
    <Stack aria-labelledby="plans-title">
      <Heading id="plans-title">{t("plans")}</Heading>
      <DataTable label={t("plans")} rows={plans} rowKey={(x) => x.code} rowState={(x) => (x.isActive ? undefined : "inactive")} columns={[
        { key: "name", header: t("planName"), kind: "name", cell: (x) => x.name + (x.isActive ? "" : ` (${t("inactive")})`) },
        { key: "limits", header: t("maxBranches"), kind: "num", cell: (x) => <Pair first={x.maxBranches} second={x.maxUsers ?? "∞"} /> },
        { key: "price", header: t("priceMonthly"), kind: "num", cell: (x) => <Pair first={money(x.priceMonthly)} second={`${money(x.priceYearly ?? x.priceMonthly * 12)} ${x.currency}`} /> },
        { key: "eb", header: t("extraBranchMonthly"), kind: "num", cell: (x) => (x.extraBranchMonthly === null ? "—" : money(x.extraBranchMonthly)) },
        { key: "eu", header: t("extraUserMonthly"), kind: "num", cell: (x) => (x.extraUserMonthly === null ? "—" : money(x.extraUserMonthly)) },
        { key: "edit", header: t("edit"), kind: "actions", cell: (x) => <Button onClick={() => setEditing(x.code)}>{t("edit")}</Button> },
      ]} />
      <div><Button icon="plus" onClick={() => setEditing("new")}>{t("newPlan")}</Button></div>
      {editing ? (
        <FormDialog key={editing} open wide title={p ? `${t("edit")}: ${p.name}` : t("newPlan")} onClose={() => setEditing(null)} onSubmit={(e) => void onSubmit(e)} pending={save.pending}
          stall={{ message: ui.stalled }} error={editing === "new" && once.earlierOf() ? null : save.error} refusal={save.refusal} submitLabel={t("save")} cancelLabel={c("cancel")}>
          <RecordedBefore answer={editing === "new" ? once.earlierOf() : null} />
          <Field label={t("planCode")} name="code" defaultValue={p?.code ?? ""} readOnly={!!p} required dir="ltr" pattern="[a-z][a-z0-9_]{1,29}" error={save.fields.code} />
          <Field label={t("planName")} name="name" defaultValue={p?.name ?? ""} required maxLength={120} error={save.fields.name} />
          <Field label={t("planNameEn")} name="nameEn" defaultValue={p?.nameEn ?? ""} maxLength={120} dir="ltr" />
          <Row>
            <Field label={t("maxBranches")} name="maxBranches" inputMode="numeric" defaultValue={p?.maxBranches ?? 1} required dir="ltr" error={save.fields.maxBranches} />
            <Field label={t("maxUsers")} name="maxUsers" inputMode="numeric" defaultValue={p?.maxUsers ?? ""} dir="ltr" error={save.fields.maxUsers} />
            <Field label={t("maxTerminals")} name="maxTerminals" inputMode="numeric" defaultValue={p?.maxTerminals ?? ""} dir="ltr" error={save.fields.maxTerminals} />
          </Row>
          <Row>
            <Field label={t("priceMonthly")} name="priceMonthly" inputMode="decimal" defaultValue={p?.priceMonthly ?? 0} required dir="ltr" error={save.fields.priceMonthly} />
            <Field label={t("priceYearly")} name="priceYearly" inputMode="decimal" defaultValue={p?.priceYearly ?? ""} dir="ltr" error={save.fields.priceYearly} />
            <Field label={t("currency")} as="select" name="currency" defaultValue={p?.currency ?? "USD"}>
              <option value="USD">USD</option><option value="SDG">SDG</option>
            </Field>
          </Row>
          <Row>
            <Field label={t("extraBranchMonthly")} name="extraBranchMonthly" inputMode="decimal" defaultValue={p?.extraBranchMonthly ?? ""} dir="ltr" error={save.fields.extraBranchMonthly} />
            <Field label={t("extraUserMonthly")} name="extraUserMonthly" inputMode="decimal" defaultValue={p?.extraUserMonthly ?? ""} dir="ltr" error={save.fields.extraUserMonthly} />
            <Field label={t("sort")} name="sort" inputMode="numeric" defaultValue={p?.sort ?? 0} dir="ltr" />
          </Row>
          <Checkbox label={t("isActive")} name="isActive" defaultChecked={p?.isActive ?? true} />
        </FormDialog>
      ) : null}
    </Stack>
  );
}

/** Payment methods (owner decision 1): account numbers are typed here by the owner, never in code. */
export function AdminMethods({ methods }: { methods: AdminMethod[] }) {
  const t = useTranslations("billing.admin");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const router = useRouter();
  const notify = useNotify();
  const once = useCreateOnce();
  const save = useActionForm(upsertPaymentMethodAction);
  const [editing, setEditing] = useState<string | null>(null);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const fd = new FormData(e.currentTarget);
    const input = {
      ...(editing && editing !== "new" ? { id: editing } : {}),
      nameAr: String(fd.get("nameAr") ?? ""), nameEn: textOrNull(fd.get("nameEn")), bankName: textOrNull(fd.get("bankName")),
      accountHolder: textOrNull(fd.get("accountHolder")), accountNumber: textOrNull(fd.get("accountNumber")),
      instructionsAr: textOrNull(fd.get("instructionsAr")), instructionsEn: textOrNull(fd.get("instructionsEn")),
      isActive: fd.get("isActive") === "on", sort: numOrNull(fd.get("sort")) ?? 0,
    };
    const res = await save.submit(editing === "new" ? once.send(input) : input);
    if (editing === "new" && (once.refused(res) || !res)) router.refresh();
    if (res?.ok) { notify.saved(t("saved"), replayed(res), byName(input.nameAr)); setEditing(null); router.refresh(); }
  }

  const m = editing === "new" ? null : methods.find((x) => x.id === editing) ?? null;
  return (
    <Stack aria-labelledby="methods-title">
      <Heading id="methods-title">{t("methods")}</Heading>
      {methods.map((x) => (
        <Row key={x.id}>
          <Text as="span">{x.nameAr} · {x.bankName ?? "—"} · <bdi dir="ltr">{x.accountNumber ?? "—"}</bdi>{x.isActive ? "" : ` (${t("inactive")})`}</Text>
          <Button onClick={() => setEditing(x.id)}>{t("edit")}</Button>
        </Row>
      ))}
      <div><Button icon="plus" onClick={() => setEditing("new")}>{t("newMethod")}</Button></div>
      {editing ? (
        <FormDialog key={editing} open wide title={m ? `${t("edit")}: ${m.nameAr}` : t("newMethod")} onClose={() => setEditing(null)} onSubmit={(e) => void onSubmit(e)} pending={save.pending}
          stall={{ message: ui.stalled }} error={editing === "new" && once.earlierOf() ? null : save.error} refusal={save.refusal} submitLabel={t("save")} cancelLabel={c("cancel")}>
          <RecordedBefore answer={editing === "new" ? once.earlierOf() : null} />
          <Field label={t("methodNameAr")} name="nameAr" defaultValue={m?.nameAr ?? ""} required maxLength={120} error={save.fields.nameAr} />
          <Field label={t("methodNameEn")} name="nameEn" defaultValue={m?.nameEn ?? ""} maxLength={120} dir="ltr" />
          <Field label={t("bankName")} name="bankName" defaultValue={m?.bankName ?? ""} maxLength={120} />
          <Field label={t("accountHolder")} name="accountHolder" defaultValue={m?.accountHolder ?? ""} maxLength={120} />
          <Field label={t("accountNumber")} name="accountNumber" defaultValue={m?.accountNumber ?? ""} maxLength={60} dir="ltr" error={save.fields.accountNumber} />
          <Field label={t("instructionsAr")} as="textarea" name="instructionsAr" defaultValue={m?.instructionsAr ?? ""} maxLength={1000} />
          <Field label={t("instructionsEn")} as="textarea" name="instructionsEn" defaultValue={m?.instructionsEn ?? ""} maxLength={1000} dir="ltr" />
          <Field label={t("sort")} name="sort" inputMode="numeric" defaultValue={m?.sort ?? 0} dir="ltr" />
          <Checkbox label={t("isActive")} name="isActive" defaultChecked={m?.isActive ?? true} />
        </FormDialog>
      ) : null}
    </Stack>
  );
}

/** The platform's WhatsApp number (owner decision 6c): the owner's «أبلغ ميزان عبر واتساب» opens a chat with it. */
export function AdminPlatformSettings({ whatsappNumber }: { whatsappNumber: string | null }) {
  const t = useTranslations("billing.admin");
  const router = useRouter();
  const notify = useNotify();
  const save = useActionForm(setPlatformSettingsAction);
  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const res = await save.submit({ whatsappNumber: textOrNull(new FormData(e.currentTarget).get("whatsappNumber")) });
    if (res?.ok) { notify.success(t("saved")); router.refresh(); }
  }
  return (
    <Stack aria-labelledby="platform-settings-title">
      <Heading id="platform-settings-title">{t("settings")}</Heading>
      <Form onSubmit={(e) => void onSubmit(e)}>
        <ErrorAlert error={save.error} refusal={save.refusal} />
        <Field label={t("whatsappNumber")} name="whatsappNumber" defaultValue={whatsappNumber ?? ""} dir="ltr" inputMode="tel" maxLength={30} error={save.fields.whatsappNumber} />
        <Row><Button variant="primary" type="submit" pending={save.pending}>{t("save")}</Button></Row>
      </Form>
    </Stack>
  );
}
