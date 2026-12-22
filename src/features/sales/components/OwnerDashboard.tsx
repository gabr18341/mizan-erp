import { getTranslations } from "next-intl/server";
import { FixLink } from "@/components/ui/FixLink";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { KpiCard, KpiGrid } from "@/components/ui/KpiCard";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Actions, Stack } from "@/components/ui/layout";
import { Heading, PageHeader } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { OwnerDashboard as Data, TrendsBlock } from "@/types/sales";
import { DashboardTrends, hasTrends } from "./DashboardTrends";
import { day, money } from "./format";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import type { BranchScope } from "@/lib/branch/list-scope";

/**
 * The owner's dashboard, phone first (PRD 07 §3): the three numbers first (sales today, what customers owe, items running low), then
 * the month's profit, cash, payables and expiry, quick actions, alerts, sales by branch and the latest operations. A block the RPC left
 * out (the member may not read it) is not shown at all.
 */
export async function OwnerDashboard({ companyId, companyName, branch = null, scope, data, trends, openBranches, can, purchases, profileIncomplete = false }: {
  companyId: string; companyName: string; data: Data | null;
  /** the period's figures against the period before, and the charts (dashboard-trends.ts); absent = none drawn */
  trends?: TrendsBlock;
  /** the branches the shell can be narrowed to (active): a stopped one's sales have no report to open; absent = all */
  openBranches?: readonly string[];
  /** the shell's current branch: the quick actions open their forms in it, and every figure and chart its report (R42) */
  branch?: string | null;
  /** the dashboard is narrowed to that branch: it says so (R42) */
  scope?: BranchScope | null;
  /** M3 «أكمل بيانات شركتك»: taxes are on and no tax number prints on the invoices; shown with the alerts, its fix the company details page */
  profileIncomplete?: boolean;
  /** T005 Task 11 (carry 7): a member who buys but does not sell gets no `recent` from the RPC; his latest purchase invoices instead */
  purchases?: { id: string; number: string | null; supplierName: string; total: number; currency: "SDG" | "USD" }[];
  /** the quick actions this member can use (a «new sale» for a member who cannot post leads to «no permission», review m-7) */
  can?: { sell: boolean; collect: boolean; posReview?: boolean; /** nav round N2: the same flags as the side menu */ expense?: boolean; inventory?: boolean; pos?: boolean;
    /** round 1, minor 6: the KPI cards link only where the member may open the page (sales reports; inventory reports) */
    salesReports?: boolean;
    /** the income statement (reports.profit.view): the profit and expense cards and the six months' chart link to it */
    incomeStatement?: boolean;
    /** T005 Task 11: «اشتريت بضاعة» (purchases.invoice.post with the cost view) and «علينا للموردين» (the payables page) */
    buy?: boolean; payables?: boolean };
}) {
  const t = await getTranslations("dashboard");
  const base = `/${companyId}`;
  if (!data) {
    return (
      <Stack gap="lg">
        <PageHeader eyebrow={t("eyebrow")} title={t("greeting")} intro={t("intro", { company: companyName })} />
        <Alert tone="warning">{t("unavailable")}</Alert>
        {profileIncomplete ? <ProfileNotice text={t("profileIncomplete")} /> : null}
      </Stack>
    );
  }
  const sdg = data.receivables?.find((r) => r.currency === "SDG");
  const usd = data.receivables?.find((r) => r.currency === "USD");

  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("greeting")} intro={<bdi>{companyName}</bdi>} />
      <BranchNote scope={scope ?? null} />

      <KpiGrid label={t("kpiLabel")}>
        {data.sales_today !== undefined ? (
          <KpiCard label={t("salesToday")} value={money(data.sales_today)} icon="trend" testId="kpi-sales-today" href={can?.salesReports ?? true ? hrefWithBranch(`${base}/sales/reports`, branch) : undefined}
            hint={t("salesTodayHint", { count: data.invoices_today ?? 0 })} />
        ) : null}
        {data.receivables !== undefined ? (
          <KpiCard label={t("debts")} value={money(sdg?.balance ?? 0)} icon="wallet" testId="kpi-debts" href={hrefWithBranch(`${base}/sales/debts`, branch)}
            tone={(sdg?.overdue ?? 0) > 0 ? "warn" : undefined}
            hint={<>{t("debtsHint", { count: sdg?.customers ?? 0, overdue: money(sdg?.overdue ?? 0) })}{usd ? ` · ${t("debtsUsd", { amount: money(usd.balance, "USD") })}` : ""}</>} />
        ) : null}
        <KpiCard label={t("lowStock")} value={String(data.low_stock_count)} icon="alert" testId="kpi-low-stock" href={can?.inventory ?? true ? hrefWithBranch(`${base}/inventory/reports/low-stock`, branch) : undefined}
          tone={data.low_stock_count > 0 ? "warn" : undefined} hint={data.low_stock_count > 0 ? t("lowStockHint") : t("lowStockNone")} />
      </KpiGrid>

      {data.alerts.length > 0 || profileIncomplete ? (
        <Stack>
          <Heading>{t("alertsTitle")}</Heading>
          {profileIncomplete ? <ProfileNotice text={t("profileIncomplete")} /> : null}
          {data.alerts.map((a) => (
            // the POS issues lead to the board that resolves them, for a member who may (fix wave 6 round 1, m5)
            <Alert key={a.code} tone="warning"
              action={a.code === "sync_issues" && can?.posReview ? <Button href={hrefWithBranch(`${base}/sales/pos-review`, branch)}>{t("openPosReview")}</Button>
                // the stale rate opens the shell's rate dialog; the items below zero lead to their report (C17, C41: nav N3)
                : a.code === "fx_stale" ? <FixLink fix={{ id: "rate" }} /> : a.code === "negative_stock" ? <FixLink fix={{ id: "negativeStock" }} /> : undefined}>
              {a.code === "subscription_ending" ? t("alert.subscription_ending", { date: day(a.ends_at) }) : t(`alert.${a.code}`, { count: a.count ?? 0 })}
            </Alert>
          ))}
        </Stack>
      ) : null}

      {trends && hasTrends(trends, data) ? (
        <Stack>
          <Heading>{t("trends.label")}</Heading>
          <DashboardTrends base={base} block={trends} data={data} branch={branch} openBranches={openBranches}
            links={{ salesReports: can?.salesReports ?? true, incomeStatement: can?.incomeStatement ?? false, debts: data.receivables !== undefined }} />
        </Stack>
      ) : null}

      <Stack>
        <Heading>{t("quickTitle")}</Heading>
        <Actions>
          {can?.sell ?? true ? <Button variant="primary" icon="plus" href={hrefWithBranch(`${base}/sales/new`, branch)}>{t("quickSale")}</Button> : null}
          {can?.buy ? <Button icon="cart" href={hrefWithBranch(`${base}/purchases/new`, branch)}>{t("quickBuy")}</Button> : null}
          {can?.collect ?? true ? <Button icon="cash" href={hrefWithBranch(`${base}/sales/collect`, branch)}>{t("quickCollect")}</Button> : null}
          {/* the way into the till of this device (nav round N2) */}
          {can?.pos ? <Button icon="terminal" href={hrefWithBranch(`${base}/pos`, branch)}>{t("quickPos")}</Button> : null}
          {/* shown only to a member who may open them, as the side menu does (audit B4: a cashier was led to «no permission») */}
          {can?.expense ?? true ? <Button icon="wallet" href={hrefWithBranch(`${base}/expense`, branch)}>{t("quickExpense")}</Button> : null}
          {can?.inventory ?? true ? <Button icon="box" href={hrefWithBranch(`${base}/inventory`, branch)}>{t("quickStock")}</Button> : null}
        </Actions>
      </Stack>

      <KpiGrid label={t("more")}>
        {data.net_profit_month !== undefined ? (
          <KpiCard label={t("profitMonth")} value={money(data.net_profit_month)} icon="chart" testId="kpi-profit-month"
            hint={data.profit_month ? t("profitDetail", { revenue: money(data.profit_month.revenue), expense: money(data.profit_month.expense) }) : undefined} />
        ) : null}
        {data.cash_balances !== undefined ? <KpiCard label={t("cash")} value={money(data.cash_balances.total)} icon="cash" testId="kpi-cash" /> : null}
        {data.payables !== undefined ? <KpiCard label={t("payables")} value={money(data.payables)} icon="bank" testId="kpi-payables" href={can?.payables ? hrefWithBranch(`${base}/purchases/payables`, branch) : undefined} /> : null}
        {/* T005 Task 6 F / Task 11: what is due to suppliers within 7 days (overdue included), per currency, with the way to pay */}
        {(data.payables_due_7d ?? []).map((p) => (
          <KpiCard key={p.currency} label={t("payablesDue", { currency: p.currency })} value={money(p.amount, p.currency)} icon="clock" testId={`kpi-payables-due-${p.currency}`}
            href={can?.payables ? hrefWithBranch(`${base}/purchases/payables`, branch) : undefined} tone={p.overdue > 0 ? "warn" : undefined}
            hint={t("payablesDueHint", { count: p.suppliers, overdue: money(p.overdue, p.currency) })} />
        ))}
        <KpiCard label={t("expiring")} value={String(data.expiring_count)} icon="clock" href={can?.inventory ?? true ? hrefWithBranch(`${base}/inventory/reports/expiry`, branch) : undefined}
          tone={data.expiring_count > 0 ? "warn" : undefined} hint={t("expiringHint", { count: data.expiring_count })} />
      </KpiGrid>

      {/* with the trends the branches are a chart there; without them (no period read) the table stays */}
      {!trends && data.branch_sales && data.branch_sales.length > 1 ? (
        <Stack>
          <Heading>{t("branchesTitle")}</Heading>
          <DataTable label={t("branchesTitle")} rows={data.branch_sales} rowKey={(b) => b.branch_id} columns={[
            { key: "name", header: t("branch"), kind: "name", cell: (b) => <bdi>{b.name}</bdi> },
            { key: "today", header: t("today"), kind: "num", cell: (b) => <bdi dir="ltr">{money(b.today)}</bdi> },
            { key: "month", header: t("month"), kind: "num", cell: (b) => <bdi dir="ltr">{money(b.month)}</bdi> },
          ]} />
        </Stack>
      ) : null}

      {data.recent === undefined && purchases ? (
        <Stack>
          <Heading>{t("recentPurchases")}</Heading>
          {purchases.length === 0 ? <BranchEmpty scope={scope}>{t("recentEmpty")}</BranchEmpty> : (
            <DataTable label={t("recentPurchases")} rows={purchases} rowKey={(r) => r.id} columns={[
              { key: "number", header: t("recentNumber"), kind: "name", cell: (r) => <Link href={hrefWithBranch(`${base}/purchases/invoices/${r.id}`, branch)}><bdi dir="ltr">{r.number ?? ""}</bdi></Link> },
              { key: "party", header: t("recentParty"), cell: (r) => <bdi>{r.supplierName}</bdi> },
              { key: "amount", header: t("recentAmount"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.total, r.currency)}</bdi> },
            ]} />
          )}
        </Stack>
      ) : null}

      {data.recent !== undefined ? (
        <Stack>
          <Heading>{t("recentTitle")}</Heading>
          {data.recent.length === 0 ? <BranchEmpty scope={scope}>{t("recentEmpty")}</BranchEmpty> : (
            <DataTable label={t("recentTitle")} rows={data.recent} rowKey={(r) => `${r.kind}:${r.id}`} columns={[
              { key: "kind", header: t("recentKind"), kind: "name", cell: (r) => <StatusBadge tone="neutral">{t(`kind.${r.kind}`)}</StatusBadge> },
              { key: "number", header: t("recentNumber"), cell: (r) => <bdi dir="ltr">{r.number}</bdi> },
              { key: "party", header: t("recentParty"), cell: (r) => <bdi>{r.party}</bdi> },
              { key: "amount", header: t("recentAmount"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.amount, r.currency)}</bdi> },
            ]} />
          )}
        </Stack>
      ) : null}
    </Stack>
  );
}

/** M3: «أكمل بيانات شركتك», with the way to the company details page (or who completes them, for a member who cannot). */
function ProfileNotice({ text }: { text: string }) {
  return <Alert tone="warning" action={<FixLink fix={{ id: "companyProfile" }} />}>{text}</Alert>;
}
