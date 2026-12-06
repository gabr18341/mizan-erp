import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { KpiCard, KpiGrid } from "@/components/ui/KpiCard";
import { List, ListItem } from "@/components/ui/List";
import { Actions, Stack } from "@/components/ui/layout";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { OwnerDashboard as Data } from "@/types/sales";
import { day, money } from "./format";

/**
 * The owner's dashboard, phone first (PRD 07 §3): the three numbers first (sales today, what customers owe, items running low), then
 * the month's profit, cash, payables and expiry, quick actions, alerts, sales by branch and the latest operations. A block the RPC left
 * out (the member may not read it) is not shown at all.
 */
export async function OwnerDashboard({ companyId, companyName, data }: { companyId: string; companyName: string; data: Data | null }) {
  const t = await getTranslations("dashboard");
  const base = `/${companyId}`;
  if (!data) {
    return (
      <Stack gap="lg">
        <PageHeader eyebrow={t("eyebrow")} title={t("greeting")} intro={t("intro", { company: companyName })} />
        <Alert tone="warning">{t("unavailable")}</Alert>
      </Stack>
    );
  }
  const sdg = data.receivables?.find((r) => r.currency === "SDG");
  const usd = data.receivables?.find((r) => r.currency === "USD");

  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("greeting")} intro={<bdi>{companyName}</bdi>} />

      <KpiGrid label={t("kpiLabel")}>
        {data.sales_today !== undefined ? (
          <KpiCard label={t("salesToday")} value={money(data.sales_today)} testId="kpi-sales-today" href={`${base}/sales/reports`}
            hint={t("salesTodayHint", { count: data.invoices_today ?? 0 })} />
        ) : null}
        {data.receivables !== undefined ? (
          <KpiCard label={t("debts")} value={money(sdg?.balance ?? 0)} testId="kpi-debts" href={`${base}/sales/debts`}
            tone={(sdg?.overdue ?? 0) > 0 ? "warn" : undefined}
            hint={<>{t("debtsHint", { count: sdg?.customers ?? 0, overdue: money(sdg?.overdue ?? 0) })}{usd ? ` · ${t("debtsUsd", { amount: money(usd.balance, "USD") })}` : ""}</>} />
        ) : null}
        <KpiCard label={t("lowStock")} value={String(data.low_stock_count)} testId="kpi-low-stock" href={`${base}/inventory/reports/low-stock`}
          tone={data.low_stock_count > 0 ? "warn" : undefined} hint={data.low_stock_count > 0 ? t("lowStockHint") : t("lowStockNone")} />
      </KpiGrid>

      {data.alerts.length > 0 ? (
        <Stack>
          <Heading>{t("alertsTitle")}</Heading>
          {data.alerts.map((a) => (
            <Alert key={a.code} tone="warning">
              {a.code === "subscription_ending" ? t("alert.subscription_ending", { date: day(a.ends_at) }) : t(`alert.${a.code}`, { count: a.count ?? 0 })}
            </Alert>
          ))}
        </Stack>
      ) : null}

      <Stack>
        <Heading>{t("quickTitle")}</Heading>
        <Actions>
          <Button variant="primary" href={`${base}/sales/new`}>{t("quickSale")}</Button>
          <Button href={`${base}/sales/collect`}>{t("quickCollect")}</Button>
          <Button href={`${base}/expense`}>{t("quickExpense")}</Button>
          <Button href={`${base}/inventory`}>{t("quickStock")}</Button>
        </Actions>
      </Stack>

      <KpiGrid label={t("more")}>
        {data.net_profit_month !== undefined ? (
          <KpiCard label={t("profitMonth")} value={money(data.net_profit_month)} testId="kpi-profit-month"
            hint={data.profit_month ? t("profitDetail", { revenue: money(data.profit_month.revenue), expense: money(data.profit_month.expense) }) : undefined} />
        ) : null}
        {data.cash_balances !== undefined ? <KpiCard label={t("cash")} value={money(data.cash_balances.total)} testId="kpi-cash" /> : null}
        {data.payables !== undefined ? <KpiCard label={t("payables")} value={money(data.payables)} testId="kpi-payables" /> : null}
        <KpiCard label={t("expiring")} value={String(data.expiring_count)} href={`${base}/inventory/reports/expiry`}
          tone={data.expiring_count > 0 ? "warn" : undefined} hint={t("expiringHint", { count: data.expiring_count })} />
      </KpiGrid>

      {data.branch_sales && data.branch_sales.length > 1 ? (
        <Stack>
          <Heading>{t("branchesTitle")}</Heading>
          <DataTable label={t("branchesTitle")} rows={data.branch_sales} rowKey={(b) => b.branch_id} columns={[
            { key: "name", header: t("branch"), kind: "name", cell: (b) => <bdi>{b.name}</bdi> },
            { key: "today", header: t("today"), kind: "num", cell: (b) => <bdi dir="ltr">{money(b.today)}</bdi> },
            { key: "month", header: t("month"), kind: "num", cell: (b) => <bdi dir="ltr">{money(b.month)}</bdi> },
          ]} />
        </Stack>
      ) : null}

      {data.recent !== undefined ? (
        <Card>
          <Stack>
            <Heading>{t("recentTitle")}</Heading>
            {data.recent.length === 0 ? <Text>{t("recentEmpty")}</Text> : (
              <List>
                {data.recent.map((r) => (
                  <ListItem key={`${r.kind}:${r.id}`}>
                    <Text as="span">{t(`kind.${r.kind}`)} <bdi dir="ltr">{r.number}</bdi> · <bdi>{r.party}</bdi> · <bdi dir="ltr">{money(r.amount, r.currency)}</bdi></Text>
                  </ListItem>
                ))}
              </List>
            )}
          </Stack>
        </Card>
      ) : null}
    </Stack>
  );
}
