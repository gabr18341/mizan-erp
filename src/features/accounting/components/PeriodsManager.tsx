"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Dialog } from "@/components/ui/Dialog";
import { Field } from "@/components/ui/Field";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { FiscalPeriodRow, FiscalYearRow } from "@/types/accounting";
import { closePeriodAction, closeYearAction, reopenPeriodAction } from "../actions";
import { fmtDate } from "./format-lite";

type Pending =
  | { kind: "close"; period: FiscalPeriodRow }
  | { kind: "reopen"; period: FiscalPeriodRow }
  | { kind: "year"; year: FiscalYearRow };

/** Fiscal years and their months: close a period, reopen (owner only, with a reason), close the year. */
export function PeriodsManager({ companyId, years, canClose, isOwner }: {
  companyId: string; years: FiscalYearRow[]; canClose: boolean; isOwner: boolean;
}) {
  const t = useTranslations("accounting.periods");
  const a = useTranslations("accounting");
  const [pending, setPending] = useState<Pending | null>(null);
  const [notice, setNotice] = useState<string | null>(null);

  if (years.length === 0) return <p className="mz-body">{t("empty")}</p>;

  return (
    <div className="mz-stack mz-stack--lg">
      {notice ? <Banner tone="info">{notice}</Banner> : null}
      {years.map((y) => {
        const allClosed = y.periods.every((p) => p.status === "closed");
        return (
          <Card key={y.id}>
            <div className="mz-stack">
              <div className="mz-row" style={{ justifyContent: "space-between" }}>
                <div className="mz-row">
                  <h2 className="mz-h-feature">
                    {t("year", { start: fmtDate(y.startDate), end: fmtDate(y.endDate) })}
                  </h2>
                  <StatusBadge tone={y.status === "open" ? "posted" : "neutral"}>{a(`status.${y.status}`)}</StatusBadge>
                </div>
                {canClose && y.status === "open" ? (
                  <div className="mz-row">
                    {!allClosed ? <span className="mz-meta">{t("closeYearHint")}</span> : null}
                    <Button disabled={!allClosed} onClick={() => { setNotice(null); setPending({ kind: "year", year: y }); }}>
                      {t("closeYear")}
                    </Button>
                  </div>
                ) : null}
              </div>
              <div className="mz-table-wrap">
                <table className="mz-table mz-table--dense">
                  <thead>
                    <tr>
                      <th scope="col">{t("from")}</th>
                      <th scope="col">{t("to")}</th>
                      <th scope="col">{t("status")}</th>
                      <th scope="col"><span className="mz-sr">{t("close")}</span></th>
                    </tr>
                  </thead>
                  <tbody>
                    {y.periods.map((p) => (
                      <tr key={p.id}>
                        <td><bdi dir="ltr">{fmtDate(p.startDate)}</bdi></td>
                        <td><bdi dir="ltr">{fmtDate(p.endDate)}</bdi></td>
                        <td>
                          <StatusBadge tone={p.status === "open" ? "posted" : "neutral"}>{a(`status.${p.status}`)}</StatusBadge>
                        </td>
                        <td>
                          <div className="mz-actions">
                            {canClose && p.status === "open" ? (
                              <Button variant="ghost" onClick={() => { setNotice(null); setPending({ kind: "close", period: p }); }}>
                                {t("close")}<span className="mz-sr"> {fmtDate(p.startDate)}</span>
                              </Button>
                            ) : null}
                            {isOwner && p.status === "closed" && y.status === "open" ? (
                              <Button variant="ghost" onClick={() => { setNotice(null); setPending({ kind: "reopen", period: p }); }}>
                                {t("reopen")}<span className="mz-sr"> {fmtDate(p.startDate)}</span>
                              </Button>
                            ) : null}
                          </div>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </div>
          </Card>
        );
      })}
      <ConfirmDialog key={pending ? `${pending.kind}-${"period" in pending ? pending.period.id : pending.year.id}` : "none"}
        companyId={companyId} pending={pending} onClose={() => setPending(null)}
        onDone={(msg) => { setPending(null); setNotice(msg); }} />
    </div>
  );
}

function ConfirmDialog({ companyId, pending, onClose, onDone }: {
  companyId: string; pending: Pending | null; onClose: () => void; onDone: (message: string) => void;
}) {
  const t = useTranslations("accounting.periods");
  const c = useTranslations("common");
  const router = useRouter();
  const close = useActionForm(closePeriodAction);
  const reopen = useActionForm(reopenPeriodAction);
  const year = useActionForm(closeYearAction);
  const active = pending?.kind === "reopen" ? reopen : pending?.kind === "year" ? year : close;

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!pending) return;
    let ok = false;
    if (pending.kind === "close") ok = !!(await close.submit({ companyId, periodId: pending.period.id }))?.ok;
    if (pending.kind === "year") ok = !!(await year.submit({ companyId, yearId: pending.year.id }))?.ok;
    if (pending.kind === "reopen") {
      const reason = String(new FormData(e.currentTarget).get("reason") ?? "");
      ok = !!(await reopen.submit({ companyId, periodId: pending.period.id, reason }))?.ok;
    }
    if (ok) {
      router.refresh();
      onDone(pending.kind === "close" ? t("closed") : pending.kind === "year" ? t("yearClosed") : t("reopened"));
    }
  }

  const title = !pending ? "" : pending.kind === "close" ? t("close") : pending.kind === "year" ? t("closeYear") : t("reopen");
  return (
    <Dialog open={!!pending} onClose={onClose} title={title} closeLabel={c("back")}>
      {pending ? (
        <form onSubmit={onSubmit} className="mz-stack">
          {active.error ? <Banner tone="error">{active.error}</Banner> : null}
          {pending.kind === "close" ? (
            <p className="mz-body">{t("closeConfirm", { from: fmtDate(pending.period.startDate), to: fmtDate(pending.period.endDate) })}</p>
          ) : null}
          {pending.kind === "year" ? <p className="mz-body">{t("closeYearConfirm")}</p> : null}
          {pending.kind === "reopen" ? (
            <Field as="textarea" label={t("reopenReason")} name="reason" required maxLength={500} hint={t("reopenHint")}
              error={reopen.fields.reason} />
          ) : null}
          <div className="mz-row">
            <Button variant={pending.kind === "reopen" ? "primary" : "danger"} type="submit" disabled={active.pending}>{title}</Button>
          </div>
        </form>
      ) : null}
    </Dialog>
  );
}
