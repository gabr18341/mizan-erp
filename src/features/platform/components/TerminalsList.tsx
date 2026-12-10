"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { List, ListItem } from "@/components/ui/List";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { TerminalRow } from "@/types/platform";
import { approveTerminalAction, revokeTerminalAction } from "../actions";
import { useState } from "react";
import { terminalErrorKey, tillPath } from "./terminal-model";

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
  const t = useTranslations("settings.terminals");
  const s = useTranslations("status.terminal");
  const c = useTranslations("common");
  const router = useRouter();
  const approve = useActionForm(approveTerminalAction);
  const revoke = useActionForm(revokeTerminalAction);
  const [confirming, setConfirming] = useState<string | null>(null);
  const te = useTranslations("settings.terminals.errors");
  const [copied, setCopied] = useState<string | null>(null);
  // every refusal of approve / revoke as its own sentence (max terminals, revoked, branch scope…), never the generic one
  const refusal = (r: typeof approve.result) => (r && !r.ok ? te(terminalErrorKey(r) ?? "other") : null);
  const error = approve.requestFailed ? approve.error : revoke.requestFailed ? revoke.error : refusal(approve.result) ?? refusal(revoke.result);
  async function copyLink(id: string) {
    const url = `${window.location.origin}${tillPath(companyId, id)}`;
    try {
      await navigator.clipboard.writeText(url);
      setCopied(t("linkCopied"));
    } catch {
      setCopied(t("linkCopyFailed", { url }));
    }
  }
  const tone = (st: TerminalRow["status"]) => (st === "active" ? "posted" : st === "pending" ? "draft" : "cancelled");

  return (
    <Card>
      {error ? <Banner tone="error">{error}</Banner> : null}
      {copied ? <Banner tone="success">{copied}</Banner> : null}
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
              <Button variant="primary" icon="terminal" href={`/${companyId}/pos`}>{t("registerHere")}</Button>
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
                      {term.status === "active" ? (
                        <>
                          {/* a full load: the till is a page of its own; opening it here makes this device that terminal */}
                          <Button icon="terminal" onClick={() => window.location.assign(tillPath(companyId, term.id))}>{t("openHere")}</Button>
                          <Button variant="ghost" onClick={() => void copyLink(term.id)}>{t("copyLink")}</Button>
                        </>
                      ) : null}
                      {term.status === "pending" ? (
                        <Button
                          disabled={approve.pending}
                          onClick={async () => {
                            const res = await approve.submit({ companyId, terminalId: term.id });
                            if (res?.ok) router.refresh();
                          }}
                        >
                          {t("approve")}
                        </Button>
                      ) : null}
                      {term.status !== "revoked" ? (
                        confirming === term.id ? (
                          <>
                            <span className="mz-meta">{t("revokeConfirm")}</span>
                            <Button
                              variant="danger"
                              disabled={revoke.pending}
                              onClick={async () => {
                                const res = await revoke.submit({ companyId, terminalId: term.id });
                                setConfirming(null);
                                if (res?.ok) router.refresh();
                              }}
                            >
                              {c("confirm")}
                            </Button>
                            <Button onClick={() => setConfirming(null)}>{c("cancel")}</Button>
                          </>
                        ) : (
                          <Button variant="danger" onClick={() => setConfirming(term.id)}>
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
