"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { TerminalRow } from "@/types/platform";
import { approveTerminalAction } from "../actions";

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
  const router = useRouter();
  const approve = useActionForm(approveTerminalAction);
  const tone = (st: TerminalRow["status"]) => (st === "active" ? "posted" : st === "pending" ? "draft" : "cancelled");

  return (
    <Card>
      {approve.error ? <Banner tone="error">{approve.error}</Banner> : null}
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
