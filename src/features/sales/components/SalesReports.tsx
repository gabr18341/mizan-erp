import { getLocale, getTranslations } from "next-intl/server";
import { PageState } from "@/components/ui/Alert";
import { DataTable } from "@/components/ui/DataTable";
import { Restricted } from "@/components/ui/Restricted";
import { Tabs } from "@/components/ui/Tabs";
import { Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import type { ItemProfitability, SalesSummary, SummaryGroup } from "@/types/sales";
import { moneyOn } from "@/lib/print/money";
import { qty } from "./format";
import { BranchEmpty } from "@/components/BranchNote";
import type { BranchScope } from "@/lib/branch/list-scope";

export const REPORT_TABS: (SummaryGroup | "profit")[] = ["day", "branch", "cashier", "item", "category", "customer", "payment_method", "profit"];

/** Sales by day / branch / cashier / item / category / customer / payment method, and item profitability (PRD 07 §4). */
export async function SalesReports({ base, active, query, summary, profit, profitAllowed, scope, held = false, problem = null }: {
  /** the list is narrowed to the shell's branch: its empty state says so (rule R42) */
  scope?: BranchScope | null;
  /** the period was not read: no table; `problem` says why when no field does */
  held?: boolean; problem?: string | null;
  base: string; active: SummaryGroup | "profit"; query: string;
  summary: SalesSummary | null; profit: ItemProfitability | null; profitAllowed: boolean;
}) {
  const [t, tm, locale] = await Promise.all([getTranslations("sales.reports"), getTranslations("sales.methods"), getLocale()]);
  const money = moneyOn(locale === "en"); // the page's table is the printed one
  const tabs = REPORT_TABS.filter((g) => g !== "profit" || profitAllowed).map((g) => ({ id: g, label: t(`group.${g}`), href: `${base}?group=${g}${query}` }));
  // a cost distributed after the sale is in the item's cost already: the line says how much of it that is
  const costCell = (cost: number, late?: number) => (late ? <div><bdi dir="ltr">{money(cost)}</bdi><Text variant="meta">{t("lateOf", { amount: money(late) })}</Text></div> : <bdi dir="ltr">{money(cost)}</bdi>);
  let body;
  if (held && !problem) body = null; // a refused date is said at its field
  else if (active === "profit") {
    if (!profitAllowed) body = <Restricted title={t("group.profit")}>{t("profitRestricted")}</Restricted>;
    else if (!profit) body = <PageState tone="error">{problem ?? t("failed")}</PageState>;
    else if (profit.rows.length === 0) body = <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty>;
    else body = (
      <DataTable label={t("group.profit")} rows={profit.rows} rowKey={(r) => r.key} columns={[
        { key: "item", header: t("key"), kind: "name", cell: (r) => <bdi>{r.label} ({r.code})</bdi> },
        { key: "qty", header: t("qty"), kind: "num", cell: (r) => <bdi dir="ltr">{qty(r.qty)}</bdi> },
        { key: "sales", header: t("sales"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.sales)}</bdi> },
        { key: "cost", header: t("cost"), kind: "num", cell: (r) => costCell(r.cost, r.late_cost) },
        { key: "margin", header: t("margin"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.margin)}</bdi> },
        { key: "pct", header: t("marginPct"), kind: "num", cell: (r) => (r.margin_pct === null ? "—" : <bdi dir="ltr">{r.margin_pct}%</bdi>) },
      ]} footer={{ item: t("total"), sales: <bdi dir="ltr">{money(profit.totals.sales)}</bdi>, cost: costCell(profit.totals.cost, profit.totals.late_cost),
        margin: <bdi dir="ltr">{money(profit.totals.margin)}</bdi> }} />
    );
  } else if (!summary) body = <PageState tone="error">{problem ?? t("failed")}</PageState>;
  else if (summary.rows.length === 0) body = <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty>;
  else {
    const label = (r: SalesSummary["rows"][number]) =>
      active === "payment_method" ? tm(r.key) : active === "category" && r.key === "none" ? t("noCategory") : r.code ? `${r.label} (${r.code})` : r.label;
    body = (
      <DataTable label={t(`group.${active}`)} rows={summary.rows} rowKey={(r) => r.key} columns={[
        { key: "key", header: t(`group.${active}`), kind: "name", cell: (r) => <bdi>{label(r)}</bdi> },
        { key: "qty", header: t("qty"), kind: "num", hidden: active !== "item" && active !== "category", cell: (r) => <bdi dir="ltr">{qty(r.qty ?? 0)}</bdi> },
        { key: "invoices", header: t("invoices"), kind: "num", cell: (r) => <bdi dir="ltr">{r.invoices}</bdi> },
        { key: "sales", header: t("sales"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.sales)}</bdi> },
        { key: "returns", header: t("returns"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.returns)}</bdi> },
        { key: "net", header: t("net"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.net)}</bdi> },
      ]} footer={{ key: t("total"), invoices: <bdi dir="ltr">{summary.totals.invoices}</bdi>, sales: <bdi dir="ltr">{money(summary.totals.sales)}</bdi>,
        returns: <bdi dir="ltr">{money(summary.totals.returns)}</bdi>, net: <bdi dir="ltr" data-testid="report-net">{money(summary.totals.net)}</bdi> }} />
    );
  }
  return (
    <Stack>
      <Tabs label={t("groupLabel")} items={tabs} active={active} />
      {body}
    </Stack>
  );
}
