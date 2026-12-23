import { useTranslations } from "next-intl";
import Link from "next/link";
import type { ReactNode } from "react";
import { Amount } from "@/components/ui/Amount";
import { Card } from "@/components/ui/Card";
import { StatusBadge } from "@/components/ui/StatusBadge";
import type { JournalListRow } from "@/types/accounting";
import { fmt, fmtDate } from "./format";
import { hrefWithBranch } from "@/lib/branch/current-branch";

const TONE = { draft: "draft", posted: "posted", reversed: "cancelled" } as const;

/** Journal entries, newest first: manual and automatic (vouchers, opening, year close, reversals). */
export function JournalList({ companyId, rows, branch, empty }: { branch: string | null; companyId: string; rows: JournalListRow[]; /** instead of the page's own words, when the list is one branch's */ empty?: ReactNode }) {
  const t = useTranslations("accounting");
  if (rows.length === 0 && empty) return <Card>{empty}</Card>;
  return (
    <Card>
      {rows.length === 0 ? (
        <p className="mz-body">{t("journals.empty")}</p>
      ) : (
        <div className="mz-table-wrap">
          <table className="mz-table">
            <thead>
              <tr>
                <th scope="col">{t("journals.number")}</th>
                <th scope="col">{t("journals.date")}</th>
                <th scope="col" className="mz-col-name">{t("journals.description")}</th>
                <th scope="col" className="mz-hide-sm">{t("journals.source")}</th>
                <th scope="col">{t("vouchers.status")}</th>
                <th scope="col" className="mz-num">{t("journals.total")}</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.id}>
                  <td>
                    <Link className="mz-link mz-code" href={hrefWithBranch(`/${companyId}/accounting/journals/${r.id}`, branch)}>
                      {r.number ?? t("status.draft")}
                    </Link>
                  </td>
                  <td><bdi dir="ltr">{fmtDate(r.entryDate)}</bdi></td>
                  <td>{r.description ?? "—"}</td>
                  <td className="mz-hide-sm">{t.has(`journals.sourceTypes.${r.sourceType}`) ? t(`journals.sourceTypes.${r.sourceType}`) : r.sourceType}</td>
                  <td><StatusBadge tone={TONE[r.status]}>{t(`status.${r.status}`)}</StatusBadge></td>
                  <td className="mz-num">{r.total ? <Amount value={fmt(r.total)} /> : "—"}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </Card>
  );
}
