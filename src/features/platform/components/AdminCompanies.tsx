"use client";

import { useTranslations } from "next-intl";
import { useRef, useState } from "react";
import type { FormEvent, ReactNode } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import type { Column } from "@/components/ui/DataTable";
import { Dialog } from "@/components/ui/Dialog";
import { ConfirmDialog, FormDialog } from "@/components/ui/dialogs";
import { DueDay } from "@/components/ui/DueDay";
import { FactGrid } from "@/components/ui/FactGrid";
import { Field } from "@/components/ui/Field";
import { Form } from "@/components/ui/Form";
import { RadioGroup } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { MoreMenu } from "@/components/ui/MoreMenu";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, Text } from "@/components/ui/text";
import { activationLoss } from "@/features/billing/activation-loss";
import type { ActivationLoss } from "@/features/billing/activation-loss";
import { endDay, isoToDisplay } from "@/lib/date/dates";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { byName, useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { AdminMemberMatch, PlanRow } from "@/types/platform";
import { adminActivateAction, adminClearPinsAction, adminExtendAction, adminFindMemberAction, adminSuspendAction } from "../actions";
import { adminHref, extendedEnd, leftOf, mainAction, toAdminCompany } from "../admin-model";
import type { AdminCompany } from "../admin-model";

type Kind = "activate" | "extend" | "suspend" | "pins";
type Credit = { companyId: string; currency: string; balance: number };
/** `credits` (T005 Task 10c, admin_billing_overview): a manual activation keeps them, the confirmation says so */
type Props = { companies: AdminCompany[]; plans: PlanRow[]; credits?: Credit[]; /** the server's clock as the page was read (CompaniesRead) */ now: number };
/** `empty`: what stands when there is none. Drawn in here, so that the list getting empty does not take an open dialog with it. */
type ListProps = Props & { empty?: ReactNode };

/**
 * The dialog on the screen. `co`: the company as the dialog shows it, kept here because a page read again may no longer list it: the dialog stays, with
 * what it says, until the person closes it. `tried`: it was sent, so what the action has to say is about it and not about the company before.
 * `sent`: a press has no answer yet (or never got one), so the dialog goes on showing what that press sent. `confirm`: fix round 1 (I1), a manual
 * activation that would drop paid add-ons or paid days waits for this blocking confirmation.
 */
type Open = { co: AdminCompany; kind: Kind; tried: boolean; sent: boolean; months: string; note: string; confirm?: { input: Activation; loss: ActivationLoss | null } };
type Activation = { companyId: string; planCode: string; months: number; paymentNote?: string };

const day = (iso: string) => isoToDisplay(endDay(iso));
const TONE = { active: "posted", trial: "draft", grace: "draft", read_only: "cancelled", suspended: "cancelled" } as const;

/** «بعد 4 أيام», «انتهى قبل يومين»: a week or less in orange, ended in red. */
function useLeft() {
  const t = useTranslations("admin");
  return (co: AdminCompany): { note?: string; tone?: "soon" | "over" } => {
    const left = leftOf(co);
    return left ? { note: t(left.key, { days: left.days }), tone: left.tone } : {};
  };
}

/**
 * What the platform team does to one company: the row's buttons and the dialogs they open. Each dialog names the company, its plan and its end,
 * so nothing is applied to the row above it by mistake. The RPCs check platform_admins.
 */
function useCompanyActions({ companies, plans, credits = [], now }: Props) {
  const t = useTranslations("admin");
  const states = useTranslations("billing.states");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const notify = useNotify();
  const { refresh, settling } = useSettledRefresh();
  const activate = useActionForm(adminActivateAction);
  const extend = useActionForm(adminExtendAction);
  const suspend = useActionForm(adminSuspendAction);
  /** one id per company's extension: a press repeated after a lost answer never adds months twice */
  const once = useCreateOnce();
  /** the extensions sent and not answered: opened again, the dialog shows that press, and pressing repeats it (same id, same end) */
  const unanswered = useRef(new Map<string, Pick<Open, "co" | "months" | "note">>());
  const lastExtended = useRef<string | null>(null);
  const [open, setOpen] = useState<Open | null>(null);
  const [months, setMonths] = useState("1");
  const [reason, setReason] = useState("");
  const confirm = open?.confirm;
  const ofThis = open?.kind === "extend" ? once.earlierOf(open.co.id) : null;
  const company = !open || open.tried || open.sent || settling ? open?.co : companies.find((x) => x.id === open.co.id) ?? open.co;
  const planName = (code: string | null) => (code ? plans.find((p) => p.code === code)?.name ?? code : t("noPlanYet"));
  const stall = { message: ui.stalled };

  const show = (co: AdminCompany, kind: Kind) => {
    const before = kind === "extend" ? unanswered.current.get(co.id) : undefined;
    setMonths(before?.months ?? "1");
    setReason("");
    setOpen({ co, months: "1", note: "", ...before, kind, tried: !!before && lastExtended.current === co.id, sent: !!before });
  };
  /** After a refusal or a lost answer the page is read again now, not under the dialog: a read that failed would take it, and what it says, away. What
   * got no answer may have been done: he is told. */
  const close = () => {
    if (open?.sent) notify.warning(c("notes.noAnswer"), byName(open.co.name), { op: "before" });
    if (open?.tried || open?.sent) refresh();
    setOpen(null);
  };
  /** An answer is for the dialog that asked, not for another opened since (a stalled one can be closed). */
  const answered = (id: string, kind: Kind, next: (o: Open) => Open | null) => setOpen((o) => (o && o.co.id === id && o.kind === kind ? next(o) : o));

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!open || !company) return;
    const data = new FormData(e.currentTarget);
    const count = Number(data.get("months"));
    const paymentNote = String(data.get("paymentNote") ?? "").trim() || undefined;
    if (open.kind === "activate") {
      const input = { companyId: company.id, planCode: String(data.get("planCode")), months: count, paymentNote };
      const plan = plans.find((p) => p.code === input.planCode);
      const loss = plan ? activationLoss(company, plan) : null;
      // fix round 1 (m6): a company holding a credit is told it is kept, even when nothing else would be lost
      if (loss || credits.some((x) => x.companyId === company.id && x.balance > 0)) { setOpen({ ...open, confirm: { input, loss } }); return; }
      await onActivate(company, input);
      return;
    }
    const id = company.id, waiting = unanswered.current.has(id);
    unanswered.current.set(id, { co: company, months: String(count), note: paymentNote ?? "" });
    lastExtended.current = id;
    setOpen({ ...open, co: company, tried: true, sent: true });
    const res = await extend.submit(once.send({ companyId: id, months: count, paymentNote, endsAt: company.subscriptionEndsAt ?? null }, id));
    const named = once.refused(res, id);
    if (!res) return; // no answer: the dialog stays as it was pressed, and the next press repeats it
    // settled: extended, or its end moved since. Any other refusal answers this press alone, not one before it whose answer was lost
    if (res.ok || named || !waiting) unanswered.current.delete(id);
    if (res.ok) {
      const ends = (res.data as { subscription_ends_at?: string } | null)?.subscription_ends_at;
      const text = ends ? t("extendedTo", { date: day(ends) }) : t("done"); // the end the server gave, not the one reckoned here
      notify.saved(text, replayed(res), byName(company.name), replayed(res) && ends ? { list: [text] } : {});
      answered(id, "extend", () => null);
      refresh();
      return;
    }
    // its end now came with the refusal, so the next press is an extension of its own
    const ends = named ? (res.detail as { endsAt?: string | null }).endsAt : undefined;
    answered(id, "extend", (o) => ({ ...o, sent: !named && waiting, co: ends === undefined ? o.co : toAdminCompany({ ...o.co, subscriptionEndsAt: ends }, now) }));
  }
  async function onActivate(co: AdminCompany, input: Activation) {
    answered(co.id, "activate", (o) => ({ ...o, co, tried: true, sent: true }));
    const res = await activate.submit(input);
    if (res) answered(co.id, "activate", (o) => (res.ok ? null : { ...o, sent: false }));
    if (res?.ok) { notify.saved(t("done"), replayed(res), byName(co.name)); refresh(); }
  }
  async function onSuspend(co: AdminCompany) {
    answered(co.id, "suspend", (o) => ({ ...o, co, tried: true, sent: true }));
    const res = await suspend.submit({ companyId: co.id, reason });
    if (res) answered(co.id, "suspend", (o) => (res.ok ? null : { ...o, sent: false }));
    if (res?.ok) { notify.saved(t("done"), replayed(res), byName(co.name)); refresh(); }
  }

  const main = (co: AdminCompany): ReactNode => {
    const kind = mainAction(co);
    return <Button aria-label={`${t(kind)}: ${co.name}`} disabled={settling} onClick={() => show(co, kind)}>{t(kind)}</Button>;
  };
  /** the main action and, beside it, the others */
  const all = (co: AdminCompany): ReactNode => (
    <MoreMenu label={t("moreOf", { name: co.name })} disabled={settling} items={[
      ...(mainAction(co) === "extend" ? [{ key: "activate", label: t("activateOther"), icon: "swap" as const, onSelect: () => show(co, "activate") }]
        : co.planCode ? [{ key: "extend", label: t("extend"), icon: "calendar" as const, onSelect: () => show(co, "extend") }] : []),
      { key: "pins", label: t("pins"), icon: "lock" as const, onSelect: () => show(co, "pins") },
      ...(co.state === "suspended" ? [] : [{ key: "suspend", label: t("suspend"), icon: "octagon" as const, danger: true, onSelect: () => show(co, "suspend") }]),
    ]}>{main(co)}</MoreMenu>
  );

  const about = company ? (
    <FactGrid columns={3} items={[
      { label: t("columns.status"), value: states(company.state) },
      { label: t("columns.plan"), value: planName(company.planCode) },
      { label: t("columns.ends"), value: company.endsAt ? <bdi dir="ltr">{day(company.endsAt)}</bdi> : "—" },
    ]} />
  ) : null;
  const ends = company && open?.kind === "extend" ? extendedEnd(company.subscriptionEndsAt, Number(months), now) : null;
  const active = open?.kind === "activate" ? activate : extend;

  const dialogs = company && open ? (
    <>
      {open.kind === "activate" || open.kind === "extend" ? (
        <FormDialog key={`${company.id}-${open.kind}`} open title={`${t(open.kind)}: ${company.name}`} onClose={close} onSubmit={(e) => void onSubmit(e)} pending={active.pending} stall={stall}
          error={!open.tried || ofThis || confirm ? null : active.error} refusal={active.refusal} submitLabel={t(open.kind)} cancelLabel={c("cancel")}>
          <RecordedBefore answer={ofThis} />
          {about}
          {open.kind === "activate" ? (
            <Field label={t("plan")} as="select" name="planCode" required defaultValue={company.planCode ?? undefined} error={open.tried ? active.fields.planCode : undefined}>
              {plans.map((p) => <option key={p.code} value={p.code}>{p.name}</option>)}
            </Field>
          ) : null}
          <Field label={t("months")} name="months" type="number" min={1} max={36} defaultValue={open.months} dir="ltr" required onChange={(e) => setMonths(e.target.value)}
            hint={ends ? t("endsAfter", { date: day(ends) }) : undefined} error={open.tried ? active.fields.months : undefined} />
          {open.kind === "extend" && company.state === "suspended" ? <Text>{t("extendSuspended")}</Text> : null}
          <Field label={t("paymentNote")} as="textarea" name="paymentNote" maxLength={500} rows={2} defaultValue={open.note} error={open.tried ? active.fields.paymentNote : undefined} />
        </FormDialog>
      ) : null}
      {open.kind === "suspend" ? (
        <ConfirmDialog open tone="danger" title={`${t("suspend")}: ${company.name}`} pending={suspend.pending} stall={stall} confirmLabel={t("suspend")} cancelLabel={c("cancel")}
          onClose={close} onConfirm={() => void onSuspend(company)} notices={<ErrorAlert error={open.tried ? suspend.error : null} refusal={suspend.refusal} />}
          reason={{ label: t("reason"), value: reason, onChange: setReason, required: true, maxLength: 500, hint: t("reasonHint"), error: open.tried ? suspend.fields.reason : undefined }}>
          <Text>{t("suspendEffect")}</Text>
          {about}
        </ConfirmDialog>
      ) : null}
      {open.kind === "pins" ? (
        <Dialog open wide title={`${t("pins")}: ${company.name}`} closeLabel={c("cancel")} onClose={close}>
          <ClearPins key={company.id} companyId={company.id} onDone={() => { notify.success(t("done")); close(); }} />
        </Dialog>
      ) : null}
      {confirm ? (
        <ConfirmDialog open title={`${t("activate")}: ${company.name}`} tone={confirm.loss ? "danger" : "default"} pending={activate.pending} stall={stall}
          confirmLabel={confirm.loss ? t("activateAnyway") : t("activate")} cancelLabel={c("cancel")} onClose={() => setOpen({ ...open, confirm: undefined })}
          notices={<ErrorAlert error={open.tried ? activate.error : null} refusal={activate.refusal} />} onConfirm={() => void onActivate(company, confirm.input)}>
          {confirm.loss ? <Text>{t("activateLoss", {
            branches: confirm.loss.branches,
            users: confirm.loss.users === "unlimited" ? t("unlimitedUsers") : confirm.loss.users,
            terminals: confirm.loss.terminals === "unlimited" ? t("unlimitedUsers") : confirm.loss.terminals,
            days: confirm.loss.daysLeft,
          })}</Text> : null}
          {credits.filter((x) => x.companyId === confirm.input.companyId && x.balance > 0).map((x) => (
            <Text key={x.currency} testId="activate-credit-kept">{t("activateCreditKept", { amount: x.balance.toFixed(2), currency: x.currency })}</Text>
          ))}
          <Link tap href={adminHref("requests")}>{t("activateUseQueue")}</Link>
        </ConfirmDialog>
      ) : null}
    </>
  ) : null;

  return { main, all, dialogs, planName };
}

/** The companies of one page of the list. It shows what the RPC returns and nothing of a company's own figures. */
export function AdminCompanies({ companies, plans, credits = [], now, empty }: ListProps) {
  const t = useTranslations("admin");
  const states = useTranslations("billing.states");
  const left = useLeft();
  const { all, dialogs, planName } = useCompanyActions({ companies, plans, credits, now });
  const limits = (co: AdminCompany) => [t("limitBranches", { count: co.maxBranches }), co.maxUsers === null ? t("limitUsersNone") : t("limitUsers", { count: co.maxUsers }),
    co.maxTerminals === null ? t("limitTerminalsNone") : t("limitTerminals", { count: co.maxTerminals })].join(" · ");
  const columns: Column<AdminCompany>[] = [
    { key: "name", header: t("columns.name"), kind: "name", cell: (co) => co.name },
    { key: "status", header: t("columns.status"), cell: (co) => <StatusBadge tone={TONE[co.state]}>{states(co.state)}</StatusBadge> },
    { key: "plan", header: t("columns.plan"), cell: (co) => planName(co.planCode) },
    { key: "ends", header: t("columns.ends"), cell: (co) => (co.endsAt ? <DueDay day={day(co.endsAt)} {...(co.state === "suspended" ? {} : left(co))} /> : "—") },
    { key: "limits", header: t("columns.limits"), cell: limits },
    { key: "credit", header: t("columns.credit"), hidden: !credits.some((x) => x.balance > 0), cell: (co) => {
      const mine = credits.filter((x) => x.companyId === co.id && x.balance > 0);
      return mine.length ? <bdi dir="ltr">{mine.map((x) => `${x.balance.toFixed(2)} ${x.currency}`).join(" · ")}</bdi> : "—";
    } },
    { key: "actions", header: t("columns.actions"), kind: "actions", cell: all },
  ];
  return (
    <>
      {companies.length === 0 ? empty : <DataTable label={t("companies")} rows={companies} rowKey={(co) => co.id} rowAttrs={() => ({ "data-testid": "admin-company" })} columns={columns} />}
      {dialogs}
    </>
  );
}

/** What ends within 30 days, or ended and is in its grace: each with the one action it needs. */
export function AdminEnding({ companies, plans, credits = [], now, empty }: ListProps) {
  const t = useTranslations("admin");
  const states = useTranslations("billing.states");
  const left = useLeft();
  const { main, dialogs, planName } = useCompanyActions({ companies, plans, credits, now });
  return (
    <>
      {companies.length === 0 ? empty : <DataTable label={t("ending")} rows={companies} rowKey={(co) => co.id} columns={[
        { key: "name", header: t("columns.name"), kind: "name", cell: (co) => <DueDay note={`${states(co.state)} · ${planName(co.planCode)}`} name={co.name} /> },
        { key: "ends", header: t("columns.ends"), cell: (co) => <DueDay {...left(co)} /> },
        { key: "actions", header: t("columns.actions"), kind: "actions", cell: main },
      ]} />}
      {dialogs}
    </>
  );
}

/**
 * fix round 1 (I4): support clears a member's approval and POS PINs (the sole owner who forgot them). The member is found by ONE exact e-mail
 * or phone (admin_member_find: platform admins only, an audited read; no page shows member ids), picked from the matches, and cleared with a
 * reason kept in the company's audit log (admin_member_clear_pins).
 */
function ClearPins({ companyId, onDone }: { companyId: string; onDone: () => void }) {
  const t = useTranslations("admin");
  const roles = useTranslations("roles");
  const find = useActionForm(adminFindMemberAction);
  const clear = useActionForm(adminClearPinsAction);
  const [matches, setMatches] = useState<AdminMemberMatch[] | null>(null);
  const [picked, setPicked] = useState<string | null>(null);

  async function onFind(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const query = String(new FormData(e.currentTarget).get("query") ?? "").trim();
    setMatches(null);
    setPicked(null);
    const res = await find.submit({ companyId, query });
    if (res?.ok) {
      setMatches(res.data);
      if (res.data.length === 1) setPicked(res.data[0].member_id);
    }
  }

  async function onClear(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!picked) return;
    const reason = String(new FormData(e.currentTarget).get("reason") ?? "").trim();
    const res = await clear.submit({ companyId, memberId: picked, reason });
    if (res?.ok) onDone();
  }

  const state = (on: boolean) => (on ? t("pinSet") : t("pinNone"));
  return (
    <Stack>
      <Form onSubmit={(e) => void onFind(e)} native>
        <ErrorAlert error={find.error} refusal={find.refusal} />
        <Field label={t("memberQuery")} name="query" dir="ltr" required maxLength={254} hint={t("memberQueryHint")} error={find.fields.query} />
        <Row><Button type="submit" pending={find.pending}>{t("find")}</Button></Row>
      </Form>
      {matches && matches.length === 0 ? <Text>{t("noMatch")}</Text> : null}
      {matches && matches.length > 0 ? (
        <Form onSubmit={(e) => void onClear(e)} native>
          <Heading>{t("pickMember")}</Heading>
          <ErrorAlert error={clear.error} refusal={clear.refusal} />
          <RadioGroup name="member" legend={t("pickMember")} value={picked ?? ""} onChange={setPicked} options={matches.map((m) => ({ value: m.member_id,
            label: `${m.full_name ?? "—"} · ${m.email ?? "—"} · ${roles.has(m.role) ? roles(m.role) : m.role} · ${t("pinState", { pin: state(m.has_pin), pos: state(m.has_pos_pin) })}` }))} />
          <Field label={t("pinsReason")} as="textarea" name="reason" maxLength={400} required error={clear.fields.reason} />
          <Row><Button variant="danger" type="submit" disabled={!picked} pending={clear.pending}>{t("clear")}</Button></Row>
        </Form>
      ) : null}
    </Stack>
  );
}
