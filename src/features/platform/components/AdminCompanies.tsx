"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { endDay } from "@/lib/date/dates";
import { recordedIn } from "@/lib/actions/recorded-read";
import type { ActionResult } from "@/lib/actions/result";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Field } from "@/components/ui/Field";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { activationLoss } from "@/features/billing/activation-loss";
import type { ActivationLoss } from "@/features/billing/activation-loss";
import type { AdminCompanyRow, AdminMemberMatch, PlanRow } from "@/types/platform";
import { adminActivateAction, adminClearPinsAction, adminExtendAction, adminFindMemberAction, adminSuspendAction } from "../actions";

type Kind = "activate" | "extend" | "suspend" | "pins";
const day = (iso: string | null) => (iso ? endDay(iso) : "—");

/** Platform team only. The RPCs check platform_admins; this page shows what they return and nothing financial. */
export function AdminCompanies({ companies, plans, credits = [] }: {
  companies: AdminCompanyRow[]; plans: PlanRow[];
  /** T005 Task 10c: the company credits (admin_billing_overview); a manual activation keeps them, the confirmation says so */
  credits?: { companyId: string; currency: string; balance: number }[];
}) {
  const t = useTranslations("admin");
  const st = useTranslations("status.company");
  const c = useTranslations("common");
  const router = useRouter();
  const activate = useActionForm(adminActivateAction);
  const extend = useActionForm(adminExtendAction);
  const suspend = useActionForm(adminSuspendAction);
  const te = useTranslations("errors");
  /** one id per company's extension: a press repeated after a lost answer never adds months twice */
  const once = useCreateOnce();
  const [open, setOpen] = useState<{ id: string; kind: Kind } | null>(null);
  const ofThis = open?.kind === "extend" ? once.earlierOf(open.id) : null;
  const [done, setDone] = useState<string | null>(null);
  // fix round 1 (I1): a manual activation that would drop paid add-ons or paid days waits for this blocking confirmation
  const [confirm, setConfirm] = useState<{ input: { companyId: string; planCode: string; months: number; paymentNote?: string }; loss: ActivationLoss | null } | null>(null);
  const active = open?.kind === "activate" ? activate : open?.kind === "extend" ? extend : suspend;

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!open) return;
    const data = new FormData(e.currentTarget);
    const months = Number(data.get("months"));
    const paymentNote = String(data.get("paymentNote") ?? "").trim() || undefined;
    setDone(null);
    if (open.kind === "activate") {
      const co = companies.find((x) => x.id === open.id);
      const plan = plans.find((p) => p.code === String(data.get("planCode")));
      const loss = co && plan ? activationLoss(co, plan) : null;
      // fix round 1 (m6): a company holding a credit is told it is kept, even when nothing else would be lost
      const hasCredit = credits.some((x) => x.companyId === open.id && x.balance > 0);
      if (loss || hasCredit) {
        setConfirm({ input: { companyId: open.id, planCode: String(data.get("planCode")), months, paymentNote }, loss });
        return;
      }
    }
    const res =
      open.kind === "activate"
        ? await activate.submit({ companyId: open.id, planCode: String(data.get("planCode")), months, paymentNote })
        : open.kind === "extend"
          ? await extend.submit(once.send({ companyId: open.id, months, paymentNote, endsAt: companies.find((x) => x.id === open.id)?.subscriptionEndsAt ?? null }, open.id))
          : await suspend.submit({ companyId: open.id, reason: String(data.get("reason")) });
    // its end moved since this page was read (or no answer came): the page read again carries the end now, so the next press is an extension of its own
    if (open.kind === "extend" && (once.refused(res, open.id) || !res)) router.refresh();
    if (res?.ok) {
      setDone(replayed(res) ? te("recorded.before") : t("done"));
      setOpen(null);
      router.refresh();
    }
  }

  return (
    <div className="mz-stack mz-stack--lg">
      {done ? <Banner tone="info">{done}</Banner> : null}
      <Card>
        {companies.length === 0 ? (
          <p className="mz-body">{t("empty")}</p>
        ) : (
          <div className="mz-table-wrap">
            <table className="mz-table">
              <thead>
                <tr>
                  <th scope="col">{t("columns.name")}</th>
                  <th scope="col">{t("columns.status")}</th>
                  <th scope="col">{t("columns.plan")}</th>
                  <th scope="col">{t("columns.ends")}</th>
                  <th scope="col">{t("columns.branches")}</th>
                  <th scope="col">
                    <span className="mz-sr">{c("edit")}</span>
                  </th>
                </tr>
              </thead>
              <tbody>
                {companies.map((co) => (
                  <tr key={co.id} className={open?.id === co.id ? "is-selected" : undefined}>
                    <td>{co.name}</td>
                    <td>
                      <StatusBadge tone={co.status === "active" ? "posted" : co.status === "trial" ? "draft" : co.status === "suspended" ? "cancelled" : "neutral"}>
                        {st(co.status)}
                      </StatusBadge>
                    </td>
                    <td>{co.planCode ?? t("noPlan")}</td>
                    <td className="mz-num">{day(co.subscriptionEndsAt ?? co.trialEndsAt)}</td>
                    <td className="mz-num">{co.maxBranches}</td>
                    <td>
                      <div className="mz-row">
                        {(["activate", "extend", "pins", "suspend"] as const).map((kind) => (
                          <Button key={kind} variant={kind === "suspend" ? "danger" : "secondary"} onClick={() => { setOpen({ id: co.id, kind }); setDone(null); }}>
                            {t(kind)}
                          </Button>
                        ))}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {confirm ? (
        <ConfirmDialog open title={t("activate")} tone={confirm.loss ? "danger" : "default"} pending={activate.pending}
          confirmLabel={confirm.loss ? t("activateAnyway") : t("activate")} cancelLabel={c("cancel")} onClose={() => setConfirm(null)}
          notices={activate.error ? <ErrorAlert error={activate.error} refusal={activate.refusal} /> : null}
          onConfirm={async () => {
            const res = await activate.submit(confirm.input);
            if (res?.ok) { setConfirm(null); setDone(t("done")); setOpen(null); router.refresh(); }
          }}>
          {confirm.loss ? <p className="mz-body">{t("activateLoss", {
            branches: confirm.loss.branches,
            users: confirm.loss.users === "unlimited" ? t("unlimitedUsers") : confirm.loss.users,
            terminals: confirm.loss.terminals === "unlimited" ? t("unlimitedUsers") : confirm.loss.terminals,
            days: confirm.loss.daysLeft,
          })}</p> : null}
          {credits.filter((x) => x.companyId === confirm.input.companyId && x.balance > 0).map((x) => (
            <p key={x.currency} className="mz-body" data-testid="activate-credit-kept">{t("activateCreditKept", { amount: x.balance.toFixed(2), currency: x.currency })}</p>
          ))}
          <p className="mz-body"><a className="mz-link" href="#requests">{t("activateUseQueue")}</a></p>
        </ConfirmDialog>
      ) : null}

      {open?.kind === "pins" ? (
        <ClearPins key={open.id} companyId={open.id} onCancel={() => setOpen(null)} onDone={() => { setDone(t("done")); setOpen(null); }} />
      ) : open ? (
        <Card>
          <form key={`${open.id}-${open.kind}`} onSubmit={onSubmit} className="mz-stack">
            <h2 className="mz-h-feature">{t(open.kind)}</h2>
            <RecordedBefore answer={ofThis} />
            <ErrorAlert error={ofThis ? null : active.error} refusal={active.refusal} />
            {open.kind === "activate" ? (
              <Field label={t("plan")} as="select" name="planCode" required error={active.fields.planCode}>
                {plans.map((p) => (
                  <option key={p.code} value={p.code}>
                    {p.name}
                  </option>
                ))}
              </Field>
            ) : null}
            {open.kind !== "suspend" ? (
              <>
                <Field label={t("months")} name="months" type="number" min={1} max={36} defaultValue={1} dir="ltr" required error={active.fields.months} />
                <Field label={t("paymentNote")} as="textarea" name="paymentNote" maxLength={500} error={active.fields.paymentNote} />
              </>
            ) : (
              <Field label={t("reason")} as="textarea" name="reason" maxLength={500} required error={active.fields.reason} />
            )}
            <div className="mz-row">
              <Button variant={open.kind === "suspend" ? "danger" : "primary"} type="submit" disabled={active.pending}>
                {t("apply")}
              </Button>
              <Button onClick={() => setOpen(null)}>{c("cancel")}</Button>
            </div>
          </form>
        </Card>
      ) : null}
    </div>
  );
}

/**
 * fix round 1 (I4): support clears a member's approval and POS PINs (the sole owner who forgot them). The member is found by ONE exact e-mail
 * or phone (admin_member_find: platform admins only, an audited read; no page shows member ids), picked from the matches, and cleared with a
 * reason kept in the company's audit log (admin_member_clear_pins).
 */
function ClearPins({ companyId, onCancel, onDone }: { companyId: string; onCancel: () => void; onDone: () => void }) {
  const t = useTranslations("admin");
  const roles = useTranslations("roles");
  const c = useTranslations("common");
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
    <Card>
      <div className="mz-stack">
        <h2 className="mz-h-feature">{t("pins")}</h2>
        <form onSubmit={onFind} className="mz-stack">
          <ErrorAlert error={find.error} refusal={find.refusal} />
          <Field label={t("memberQuery")} name="query" dir="ltr" required maxLength={254} hint={t("memberQueryHint")} error={find.fields.query} />
          <div className="mz-row">
            <Button type="submit" disabled={find.pending}>{t("find")}</Button>
            <Button onClick={onCancel}>{c("cancel")}</Button>
          </div>
        </form>
        {matches && matches.length === 0 ? <p className="mz-body">{t("noMatch")}</p> : null}
        {matches && matches.length > 0 ? (
          <form onSubmit={onClear} className="mz-stack">
            <ErrorAlert error={clear.error} refusal={clear.refusal} />
            <fieldset className="mz-stack">
              <legend className="mz-body">{t("pickMember")}</legend>
              {matches.map((m) => (
                <label key={m.member_id} className="mz-row">
                  <input type="radio" name="member" value={m.member_id} checked={picked === m.member_id} onChange={() => setPicked(m.member_id)} />
                  <span className="mz-body">
                    {`${m.full_name ?? "—"} · ${m.email ?? "—"} · ${roles.has(m.role) ? roles(m.role) : m.role} · `}
                    {t("pinState", { pin: state(m.has_pin), pos: state(m.has_pos_pin) })}
                  </span>
                </label>
              ))}
            </fieldset>
            <Field label={t("pinsReason")} as="textarea" name="reason" maxLength={400} required error={clear.fields.reason} />
            <div className="mz-row">
              <Button variant="danger" type="submit" disabled={!picked || clear.pending}>{t("clear")}</Button>
            </div>
          </form>
        ) : null}
      </div>
    </Card>
  );
}
