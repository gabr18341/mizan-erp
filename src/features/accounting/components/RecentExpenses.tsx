import { useLocale, useTranslations } from "next-intl";
import type { ReactNode } from "react";
import { Amount } from "@/components/ui/Amount";
import { Card } from "@/components/ui/Card";
import { Link } from "@/components/ui/Link";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { StatusBadge } from "@/components/ui/StatusBadge";
import type { AccountRow, VoucherRow } from "@/types/accounting";
import { expenseLabel } from "./expense-kinds";
import { fmt, fmtDate } from "./format";

/** «آخر العمليات»: the merchant's latest expenses in plain words («دفعت مصروف كهرباء»), never «سند صرف». */
export function RecentExpenses({ companyId, branch = null, items, accounts, note, empty }: {
  companyId: string; branch?: string | null;
  items: VoucherRow[]; accounts: AccountRow[];
  /** the list follows the shell's branch: the line that says so, and its empty state (BranchNote, BranchEmpty) */
  note?: ReactNode; empty?: ReactNode;
}) {
  const t = useTranslations("expense");
  const locale = useLocale();
  const byId = new Map(accounts.map((a) => [a.id, a]));
  return (
    <Card>
      <div className="mz-stack" id="recent-expenses">
        <h2 className="mz-h-feature">{t("recent")}</h2>
        {note}
        {items.length === 0 ? (
          empty ?? <p className="mz-body">{t("recentEmpty")}</p>
        ) : (
          <ul className="mz-feed" data-testid="recent-activity">
            {items.map((v) => (
              <li key={v.id}>
                <div>
                  <div>{t("line", { kind: expenseLabel(byId.get(v.counterAccountId ?? ""), t, locale) })}</div>
                  <div className="mz-meta">
                    <bdi dir="ltr">{fmtDate(v.voucherDate)}</bdi>
                    {v.counterpartyName ? <> · <bdi>{v.counterpartyName}</bdi></> : null}
                    {v.notes ? ` · ${v.notes}` : ""}
                  </div>
                </div>
                <div className="mz-row">
                  {v.status === "cancelled" ? <StatusBadge tone="cancelled">{t("cancelled")}</StatusBadge> : null}
                  <Link href={hrefWithBranch(`/${companyId}/accounting/vouchers/${v.id}`, branch)}>{t("voucher")}<span className="mz-sr"> {v.number ?? ""}</span></Link>
                  <Amount value={fmt(v.amount, "merchant", v.currency)} currency={v.currency} tone="out" />
                </div>
              </li>
            ))}
          </ul>
        )}
      </div>
    </Card>
  );
}
