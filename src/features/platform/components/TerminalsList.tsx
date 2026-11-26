"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { TerminalRow } from "@/types/platform";
import { approveTerminalAction, revokeTerminalAction } from "../actions";
import { useState } from "react";

export function TerminalsList({
  companyId,
  terminals,
  branchNames,
}: {
  companyId: string;
  terminals: TerminalRow[];
  branchNames: Record<string, string>;
}) {
  const t = useTranslations("settings.terminals");
  const s = useTranslations("status.terminal");
  const c = useTranslations("common");
  const router = useRouter();
  const approve = useActionForm(approveTerminalAction);
  const revoke = useActionForm(revokeTerminalAction);
  const [confirming, setConfirming] = useState<string | null>(null);
  const tone = (st: TerminalRow["status"]) => (st === "active" ? "posted" : st === "pending" ? "draft" : "cancelled");

  return (
    <Card>
      {approve.error ?? revoke.error ? <Banner tone="error">{approve.error ?? revoke.error}</Banner> : null}
      {terminals.length === 0 ? (
        <p className="mz-body">{t("empty")}</p>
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
