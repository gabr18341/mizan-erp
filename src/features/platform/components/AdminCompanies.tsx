"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Field } from "@/components/ui/Field";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { AdminCompanyRow, PlanRow } from "@/types/platform";
import { adminActivateAction, adminClearPinsAction, adminExtendAction, adminSuspendAction } from "../actions";

type Kind = "activate" | "extend" | "suspend" | "pins";
const day = (iso: string | null) => (iso ? iso.slice(0, 10) : "—");

/** Platform team only. The RPCs check platform_admins; this page shows what they return and nothing financial. */
export function AdminCompanies({ companies, plans }: { companies: AdminCompanyRow[]; plans: PlanRow[] }) {
  const t = useTranslations("admin");
  const st = useTranslations("status.company");
  const c = useTranslations("common");
  const router = useRouter();
  const activate = useActionForm(adminActivateAction);
  const extend = useActionForm(adminExtendAction);
  const suspend = useActionForm(adminSuspendAction);
  const pins = useActionForm(adminClearPinsAction);
  const [open, setOpen] = useState<{ id: string; kind: Kind } | null>(null);
  const [done, setDone] = useState(false);
  const active = open?.kind === "activate" ? activate : open?.kind === "extend" ? extend : open?.kind === "pins" ? pins : suspend;

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!open) return;
    const data = new FormData(e.currentTarget);
    const months = Number(data.get("months"));
    const paymentNote = String(data.get("paymentNote") ?? "").trim() || undefined;
    setDone(false);
    const res =
      open.kind === "activate"
        ? await activate.submit({ companyId: open.id, planCode: String(data.get("planCode")), months, paymentNote })
        : open.kind === "extend"
          ? await extend.submit({ companyId: open.id, months, paymentNote })
          : open.kind === "pins"
            ? await pins.submit({ companyId: open.id, memberId: String(data.get("memberId") ?? "").trim(), reason: String(data.get("reason") ?? "").trim() })
            : await suspend.submit({ companyId: open.id, reason: String(data.get("reason")) });
    if (res?.ok) {
      setDone(true);
      setOpen(null);
      router.refresh();
    }
  }

  return (
    <div className="mz-stack mz-stack--lg">
      {done ? <Banner tone="info">{t("done")}</Banner> : null}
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
                          <Button key={kind} variant={kind === "suspend" ? "danger" : "secondary"} onClick={() => { setOpen({ id: co.id, kind }); setDone(false); }}>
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

      {open ? (
        <Card>
          <form key={`${open.id}-${open.kind}`} onSubmit={onSubmit} className="mz-stack">
            <h2 className="mz-h-feature">{t(open.kind)}</h2>
            {active.error ? <Banner tone="error">{active.error}</Banner> : null}
            {open.kind === "activate" ? (
              <Field label={t("plan")} as="select" name="planCode" required error={active.fields.planCode}>
                {plans.map((p) => (
                  <option key={p.code} value={p.code}>
                    {p.name}
                  </option>
                ))}
              </Field>
            ) : null}
            {open.kind === "pins" ? (
              <>
                <Field label={t("memberId")} name="memberId" dir="ltr" required hint={t("memberIdHint")} error={active.fields.memberId} />
                <Field label={t("pinsReason")} as="textarea" name="reason" maxLength={400} required error={active.fields.reason} />
              </>
            ) : open.kind !== "suspend" ? (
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
