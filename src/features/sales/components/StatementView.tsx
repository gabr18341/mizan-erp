import { getLocale, getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { LedgerTable } from "@/components/ui/LedgerTable";
import { Stack } from "@/components/ui/layout";
import type { CustomerStatement } from "@/types/sales";
import { moneyOn } from "@/lib/print/money";
import { day } from "./format";

export async function StatementView({ st }: { st: CustomerStatement }) {
  const [t, locale] = await Promise.all([getTranslations("sales.statement"), getLocale()]);
  const cur = st.currency;
  const plain = (v: number) => moneyOn(locale === "en")(v, cur); // the page's table is the printed one
  const src = (s: string) => (t.has(`source.${s}`) ? t(`source.${s}`) : t("source.other"));
  return (
    <Stack>
      {st.branch_scoped ? <Alert tone="info">{t("branchScoped")}</Alert> : null}
      {st.truncated ? <Alert tone="warning">{t("truncated")}</Alert> : null}
      <LedgerTable
        label={t("title", { name: st.customer.name })}
        opening={plain(st.opening_balance)}
        totals={{ debit: plain(st.totals.debit), credit: plain(st.totals.credit), closing: plain(st.closing_balance) }}
        labels={{ date: t("date"), reference: t("reference"), description: t("description"), debit: t("debit"), credit: t("credit"), balance: t("balance"), opening: t("opening"), closing: t("closing") }}
        rows={st.rows.map((r) => ({
          key: `${r.entry_id}:${r.line_no}`, date: day(r.entry_date),
          reference: <>{src(r.source_type)} <bdi dir="ltr">{r.number}</bdi></>,
          description: r.memo ?? r.description ?? "",
          debit: r.debit > 0 ? plain(r.debit) : null, credit: r.credit > 0 ? plain(r.credit) : null, balance: plain(r.balance),
        }))}
      />
    </Stack>
  );
}
