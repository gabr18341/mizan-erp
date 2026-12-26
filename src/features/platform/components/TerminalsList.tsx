"use client";

import { useLocale, useTranslations } from "next-intl";
import { FixLink } from "@/components/ui/FixLink";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { List, ListItem } from "@/components/ui/List";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { TerminalRow } from "@/types/platform";
import { approveTerminalAction, reinstateTerminalAction, revokeTerminalAction } from "../actions";
import { useState, useSyncExternalStore } from "react";
import { terminalsOnDevice } from "@/pos/device-terminals";
import { terminalErrorKey, tillPath } from "./terminal-model";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";
import { ErrorAlert } from "@/components/ui/Alert";
import { byName, useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";

const subscribe = (onChange: () => void) => {
  window.addEventListener("storage", onChange);
  return () => window.removeEventListener("storage", onChange);
};

export function TerminalsList({
  companyId,
  terminals,
  branchNames,
  canUse = false,
}: {
  companyId: string;
  terminals: TerminalRow[];
  branchNames: Record<string, string>;
  /** pos.use: this member can register the device he is on from «نقطة البيع» (a hint; terminal_register decides) */
  canUse?: boolean;
}) {
  const keepBranch = useKeepBranch();
  const t = useTranslations("settings.terminals");
  const s = useTranslations("status.terminal");
  const c = useTranslations("common");
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const approve = useActionForm(approveTerminalAction);
  const revoke = useActionForm(revokeTerminalAction);
  // a revoked device back to active (terminal_reinstate, nav round N4 item 7): same branch scope and plan rule as an approval
  const reinstate = useActionForm(reinstateTerminalAction);
  const [confirming, setConfirming] = useState<string | null>(null);
  const te = useTranslations("settings.terminals.errors");
  const locale = useLocale();
  // a terminal belongs to ONE device (round 1, I-3): the till opens only on the device that stored this terminal's id
  const mine = useSyncExternalStore(subscribe, () => terminalsOnDevice(window.localStorage, companyId).join(","), () => "").split(",");
  // every refusal of approve / revoke as its own sentence (max terminals, revoked, branch scope…), never the generic one
  const refusal = (r: typeof approve.result) => (r && !r.ok ? te(terminalErrorKey(r) ?? "other") : null);
  // «فعّل الفرع أولاً»: the branches page, back here after (review M10)
  const reinstateBranchStopped = !!reinstate.result && !reinstate.result.ok && terminalErrorKey(reinstate.result) === "branchInactive";
  const reinstateRefusal = reinstate.result && !reinstate.result.ok
    ? te(terminalErrorKey(reinstate.result) === "branchInactive" ? "reinstateBranchInactive" : terminalErrorKey(reinstate.result) ?? "other") : null;
  const error = approve.requestFailed ? approve.error : revoke.requestFailed ? revoke.error : reinstate.requestFailed ? reinstate.error
    : refusal(approve.result) ?? refusal(revoke.result) ?? reinstateRefusal;
  const seen = (at: string | null) =>
    at ? new Intl.DateTimeFormat(locale === "en" ? "en-GB" : "ar-SD-u-nu-latn", { dateStyle: "medium", timeStyle: "short", timeZone: "Africa/Khartoum" }).format(new Date(at)) : null;
  const tone = (st: TerminalRow["status"]) => (st === "active" ? "posted" : st === "pending" ? "draft" : "cancelled");

  return (
    <Card>
      <ErrorAlert error={error} action={reinstateBranchStopped ? <FixLink fix={{ id: "branches" }} /> : undefined} />
      {/* principle 3: the list's primary action in its header too, for a member who may register the device he is on */}
      {canUse && terminals.length > 0 ? (
        <div className="mz-row">
          {/* this device may already be one of the rows: the entry page shows its state (nav N2 re-review minor 4) */}
          <Button variant="primary" icon="terminal" href={keepBranch(`/${companyId}/pos`)}>{t("openHere")}</Button>
        </div>
      ) : null}
      {terminals.length === 0 ? (
        // what the list is for and the two steps that fill it (nav round N2): the cashier registers the device, a manager approves it
        <div className="mz-stack">
          <p className="mz-body">{t("empty")}</p>
          <List>
            <ListItem>{t("step1")}</ListItem>
            <ListItem>{t("step2")}</ListItem>
          </List>
          {canUse ? (
            <div>
              <Button variant="primary" icon="terminal" href={keepBranch(`/${companyId}/pos`)}>{t("registerHere")}</Button>
            </div>
          ) : null}
        </div>
      ) : (
        <div className="mz-table-wrap">
          <table className="mz-table">
            <thead>
              <tr>
                <th scope="col">{t("columns.code")}</th>
                <th scope="col">{t("columns.name")}</th>
                <th scope="col">{t("columns.branch")}</th>
                <th scope="col">{t("columns.status")}</th>
                <th scope="col">
                  <span className="mz-sr">{t("approve")}</span>
                </th>
              </tr>
            </thead>
            <tbody>
              {terminals.map((term) => (
                <tr key={term.id}>
                  <td>
                    <bdi dir="ltr">{term.code}</bdi>
                  </td>
                  <td>{term.name}</td>
                  <td>{branchNames[term.branchId] ?? ""}</td>
                  <td>
                    <StatusBadge tone={tone(term.status)}>{s(term.status)}</StatusBadge>
                  </td>
                  <td>
                    <div className="mz-row">
                      {term.status === "active" && mine.includes(term.id) ? (
                        // this device is that terminal (it stored its id): reopen the till here, e.g. after the browser's data was cleared
                        <>
                          <span className="mz-meta">{t("thisDevice")}</span>
                          <Button icon="terminal" onClick={() => window.location.assign(tillPath(companyId, term.id))}>{t("openHere")}</Button>
                        </>
                      ) : null}
                      {term.status === "active" && !mine.includes(term.id) ? (
                        // another device's terminal: never opened here (two devices on one terminal clash on numbers and shifts)
                        <span className="mz-meta">
                          {seen(term.lastSeenAt) ? t("otherDeviceSeen", { name: term.name, at: seen(term.lastSeenAt)! }) : t("otherDevice", { name: term.name })}
                        </span>
                      ) : null}
                      {term.status === "pending" ? (
                        <Button
                          disabled={approve.pending || settling}
                          onClick={async () => {
                            const res = await approve.submit({ companyId, terminalId: term.id });
                            if (res?.ok) { notify.success(t("approved"), { doc: byName(term.code) }); refresh(); }
                          }}
                        >
                          {t("approve")}
                        </Button>
                      ) : null}
                      {term.status === "revoked" ? (
                        <Button
                          disabled={reinstate.pending || settling}
                          onClick={async () => {
                            const res = await reinstate.submit({ companyId, terminalId: term.id });
                            if (res?.ok) { notify.success(t("reinstated"), { doc: byName(term.code) }); refresh(); }
                          }}
                        >
                          {t("reinstate")}
                        </Button>
                      ) : null}
                      {term.status !== "revoked" ? (
                        confirming === term.id ? (
                          <>
                            <span className="mz-meta">{t("revokeConfirm")}</span>
                            <Button
                              variant="danger"
                              disabled={revoke.pending || settling}
                              onClick={async () => {
                                const res = await revoke.submit({ companyId, terminalId: term.id });
                                setConfirming(null);
                                if (res?.ok) { notify.success(t("revoked"), { doc: byName(term.code) }); refresh(); }
                              }}
                            >
                              {c("confirm")}
                            </Button>
                            <Button onClick={() => setConfirming(null)}>{c("cancel")}</Button>
                          </>
                        ) : (
                          <Button variant="danger" disabled={settling} onClick={() => setConfirming(term.id)}>
                            {t("revoke")}
                          </Button>
                        )
                      ) : null}
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </Card>
  );
}
