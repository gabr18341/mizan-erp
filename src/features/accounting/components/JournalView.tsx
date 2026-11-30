import Decimal from "decimal.js";
import { useLocale, useTranslations } from "next-intl";
import { Amount } from "@/components/ui/Amount";
import { Card } from "@/components/ui/Card";
import type { AccountRow, JournalDetail } from "@/types/accounting";
import { fmt } from "./format";

/** A posted or reversed entry: read only (posted documents never change). */
export function JournalView({ entry, accounts, branches = [] }: {
  entry: JournalDetail;
  accounts: AccountRow[];
  branches?: { id: string; nameAr: string; nameEn: string | null }[];
}) {
  const t = useTranslations("accounting.journals");
  const locale = useLocale();
  const byId = new Map(accounts.map((a) => [a.id, a]));
  const branchName = (id: string) => {
    const b = branches.find((x) => x.id === id);
    return b ? (locale === "en" && b.nameEn ? b.nameEn : b.nameAr) : "—";
  };
  const sum = (k: "debit" | "credit") =>
    entry.lines.reduce((acc, l) => acc.plus(l[k] || "0"), new Decimal(0)).toFixed(2);
  return (
    <Card>
      <div className="mz-table-wrap">
        <table className="mz-table">
          <thead>
            <tr>
              <th scope="col">{t("account")}</th>
              <th scope="col" className="mz-hide-sm">{t("memo")}</th>
              <th scope="col" className="mz-num">{t("debit")}</th>
              <th scope="col" className="mz-num">{t("credit")}</th>
            </tr>
          </thead>
          <tbody>
            {entry.lines.map((l, i) => {
              const a = byId.get(l.accountId);
              return (
                <tr key={i}>
                  <td className="mz-col-name">
                    <span className="mz-tree__name">
                      <span><span className="mz-code">{a?.code}</span> {a ? (locale === "en" && a.nameEn ? a.nameEn : a.nameAr) : ""}</span>
                      {/* Automatic inter-branch line (1155): added by the engine, never edited by hand. */}
                      {l.counterpartyBranchId ? (
                        <>
                          <span className="mz-tag" title={t("automaticHint")} data-testid="automatic-line">{t("automatic")}</span>
                          <span className="mz-meta">{t("counterparty", { branch: branchName(l.counterpartyBranchId) })}</span>
                        </>
                      ) : null}
                    </span>
                  </td>
                  <td className="mz-hide-sm">{l.memo ?? ""}</td>
                  <td className="mz-num">{l.debit ? <Amount value={fmt(l.debit)} /> : ""}</td>
                  <td className="mz-num">{l.credit ? <Amount value={fmt(l.credit)} /> : ""}</td>
                </tr>
              );
            })}
          </tbody>
          <tfoot>
            <tr>
              <td>{t("totals")}</td>
              <td className="mz-hide-sm" />
              <td className="mz-num"><Amount value={fmt(sum("debit"))} /></td>
              <td className="mz-num"><Amount value={fmt(sum("credit"))} /></td>
            </tr>
          </tfoot>
        </table>
      </div>
    </Card>
  );
}
