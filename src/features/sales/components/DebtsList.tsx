import { getTranslations } from "next-intl/server";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { Actions } from "@/components/ui/layout";
import { EmptyState } from "@/components/ui/states";
import type { ArAging, CustomerRow } from "@/types/sales";
import { money } from "./format";
import { RemindButton } from "./RemindButton";

type Row = ArAging["rows"][number];

/** «الديون» for the shop owner (PRD 04 §7): who owes, how much, since when, and a WhatsApp reminder for each. */
export async function DebtsList({ companyId, aging, phones, canCollect }: { companyId: string; aging: ArAging; phones: Map<string, CustomerRow>; canCollect: boolean }) {
  const t = await getTranslations("sales.debts");
  const rows = aging.rows.filter((r) => r.balance > 0);
  if (rows.length === 0) return <EmptyState>{t("empty")}</EmptyState>;
  const since = (r: Row) => (r.d90_plus > 0 ? "d90_plus" : r.d61_90 > 0 ? "d61_90" : r.d31_60 > 0 ? "d31_60" : "d0_30");
  return (
    <DataTable label={t("title")} rows={rows} rowKey={(r) => r.customer_id} rowAttrs={(r) => ({ "data-testid": `debt-${r.code}` })}
      rowState={(r) => (r.overdue > 0 ? "bad" : undefined)} columns={[
        { key: "customer", header: t("customer"), kind: "name", cell: (r) => <bdi>{r.name}</bdi> },
        { key: "balance", header: t("balance"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.balance, r.currency)}</bdi> },
        { key: "since", header: t("since"), cell: (r) => t(`age.${since(r)}`) },
        { key: "overdue", header: t("overdue"), kind: "num", cell: (r) => (r.overdue > 0 ? <bdi dir="ltr">{money(r.overdue, r.currency)}</bdi> : "—") },
        { key: "actions", header: t("remind"), kind: "actions", cell: (r) => (
          <Actions>
            <RemindButton companyId={companyId} customerId={r.customer_id} name={r.name} phone={phones.get(r.customer_id)?.phone ?? null} total={money(r.balance, r.currency)} />
            <Button variant="ghost" href={`/${companyId}/sales/customers/${r.customer_id}/statement`}>{t("statement")}</Button>
            {canCollect ? <Button variant="ghost" href={`/${companyId}/sales/collect?customer=${r.customer_id}`}>{t("collect")}</Button> : null}
          </Actions>
        ) },
      ]} />
  );
}
