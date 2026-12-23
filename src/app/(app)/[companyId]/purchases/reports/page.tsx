import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert } from "@/components/ui/Alert";
import { DataTable } from "@/components/ui/DataTable";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintReportHeader } from "@/components/ui/PrintDocument";
import type { PrintTerm } from "@/components/ui/PrintDocument";
import { Restricted } from "@/components/ui/Restricted";
import { Tabs } from "@/components/ui/Tabs";
import { PageHeader } from "@/components/ui/text";
import { CsvDownload } from "@/features/purchases/components/CsvDownload";
import { money, qty } from "@/features/purchases/components/format";
import { purchasesService } from "@/features/purchases/service";
import { RangeFilter } from "@/features/sales/components/RangeFilter";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import type { PurchasesSummaryGroup } from "@/types/purchases";
import { purchaseShell } from "../purchases-ctx";
import { companyLetterhead } from "../../print-letterhead";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

const DAY = /^\d{4}-\d{2}-\d{2}$/;
const pick = (v: string | string[] | undefined) => (typeof v === "string" && DAY.test(v) ? v : undefined);
const TABS = ["day", "supplier", "item", "aging"] as const;

export default function PurchaseReportsPage({ params, searchParams }: PageProps<"/[companyId]/purchases/reports">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="report" />}>
      <Reports params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/**
 * Purchase reports (PRD 07 §5, R1/R2): purchases by day, supplier or item over a period (in pounds: returns netted), and the suppliers'
 * aging (in each supplier's currency, never summed across). Each exports to CSV and prints (A4 landscape; on a phone too).
 */
async function Reports({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, () => true);
  if (refusal || !shell) return refusal;
  const [t, tShell] = await Promise.all([getTranslations("purchases.reports"), getTranslations("shell")]);
  const tab = TABS.find((x) => x === sp.group) ?? "day";
  const branch = currentBranchId(sp, shell.branches);
  const range = { from: pick(sp.from), to: pick(sp.to), branchIds: branch ? [branch] : undefined };
  const agingAllowed = !!(shell.can.purchasePayment || shell.can.suppliersManage);
  const [summary, aging, letterhead] = await Promise.all([
    tab === "aging" ? null : purchasesService.summary(companyId, { ...range, groupBy: tab as PurchasesSummaryGroup }),
    tab === "aging" && agingAllowed ? purchasesService.apAging(companyId, { branchIds: range.branchIds }) : null,
    companyLetterhead(companyId),
  ]);
  // unified printing: what the printed report covers (its period and branch), under the letterhead
  const branchRow = branch ? shell.branches.find((b) => b.id === branch) : undefined;
  const printed: PrintTerm[] = [
    ...(tab !== "aging" && range.from ? [{ term: t("from"), value: <bdi dir="ltr">{range.from}</bdi> }] : []),
    ...(tab !== "aging" && range.to ? [{ term: t("to"), value: <bdi dir="ltr">{range.to}</bdi> }] : []),
    ...(branchRow ? [{ term: tShell("branch"), value: <bdi>{branchRow.nameAr}</bdi> }] : []),
  ];
  const base = `/${companyId}/purchases/reports`;
  const scope = branchScope(shell, sp, base);
  const query = `${range.from ? `&from=${range.from}` : ""}${range.to ? `&to=${range.to}` : ""}${branch ? `&branch=${branch}` : ""}`;
  let body;
  if (tab === "aging") {
    if (!agingAllowed) body = <Restricted title={t("group.aging")}>{t("agingWho")}</Restricted>;
    else if (!aging) body = <Alert tone="error">{t("failed")}</Alert>;
    else if (aging.rows.length === 0) body = <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty>;
    else {
      const cols = ["name", "currency", "balance", "not_due", "d0_30", "d31_60", "d61_90", "d90_plus"] as const;
      body = (
        <Stack>
          <NoPrint><CsvDownload fileName={`${t("fileAging")}.csv`} header={cols.map((c) => t(`col.${c}`))}
            rows={aging.rows.map((r) => cols.map((c) => (c === "name" ? r.name : c === "currency" ? r.currency : r[c])))} /></NoPrint>
          <DataTable label={t("group.aging")} rows={aging.rows} rowKey={(r) => r.supplier_id} rowAttrs={(r) => ({ "data-testid": `aging-${r.code}` })} columns={[
            { key: "name", header: t("col.name"), kind: "name", cell: (r) => <bdi>{r.name}</bdi> },
            ...(["balance", "not_due", "d0_30", "d31_60", "d61_90", "d90_plus"] as const).map((k) => ({
              key: k, header: t(`col.${k}`), kind: "num" as const, cell: (r: (typeof aging.rows)[number]) => <bdi dir="ltr">{money(r[k], r.currency)}</bdi>,
            })),
          ]} />
        </Stack>
      );
    }
  } else if (!summary?.ok) body = <Alert tone="error">{t("failed")}</Alert>;
  else if (summary.data.rows.length === 0) body = <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty>;
  else {
    const s = summary.data;
    const label = (r: (typeof s.rows)[number]) => (r.code ? `${r.label} (${r.code})` : r.label);
    body = (
      <Stack>
        <NoPrint><CsvDownload fileName={`${t("fileSummary")}-${tab}.csv`} header={[t(`group.${tab}`), ...(tab === "item" ? [t("col.qty")] : []), t("col.invoices"), t("col.purchases"), t("col.returns"), t("col.net")]}
          rows={s.rows.map((r) => [label(r), ...(tab === "item" ? [r.qty ?? 0] : []), r.invoices, r.purchases, r.returns, r.net])} /></NoPrint>
        <DataTable label={t(`group.${tab}`)} rows={s.rows} rowKey={(r) => r.key} columns={[
          { key: "key", header: t(`group.${tab}`), kind: "name", cell: (r) => <bdi>{label(r)}</bdi> },
          { key: "qty", header: t("col.qty"), kind: "num", hidden: tab !== "item", cell: (r) => <bdi dir="ltr">{qty(r.qty ?? 0)}</bdi> },
          { key: "invoices", header: t("col.invoices"), kind: "num", cell: (r) => <bdi dir="ltr">{r.invoices}</bdi> },
          { key: "purchases", header: t("col.purchases"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.purchases)}</bdi> },
          { key: "returns", header: t("col.returns"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.returns)}</bdi> },
          { key: "net", header: t("col.net"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.net)}</bdi> },
        ]} footer={{ key: t("total"), invoices: <bdi dir="ltr">{s.totals.invoices}</bdi>, purchases: <bdi dir="ltr">{money(s.totals.purchases)}</bdi>,
          returns: <bdi dir="ltr">{money(s.totals.returns)}</bdi>, net: <bdi dir="ltr" data-testid="purchases-net">{money(s.totals.net)}</bdi> }} />
      </Stack>
    );
  }
  return (
    <Stack gap="lg">
      <PrintReportHeader {...letterhead} title={`${t("title")} — ${t(`group.${tab}`)}`} scope={printed} />
      <PageHeader title={t("title")} intro={t("intro")} actions={<NoPrint><Actions><PrintAction label={t("print")} /></Actions></NoPrint>} />
      <NoPrint>
        {tab !== "aging" ? <RangeFilter action={base} from={range.from ?? ""} to={range.to ?? ""} keep={{ group: tab, ...(branch ? { branch } : {}) }}
          labels={{ from: t("from"), to: t("to"), apply: t("apply") }} /> : null}
      </NoPrint>
      <BranchNote scope={scope} />
      <Tabs label={t("groupLabel")} active={tab} items={TABS.map((g) => ({ id: g, label: t(`group.${g}`), href: hrefWithBranch(`${base}?group=${g}${query}`, branch) }))} />
      {body}
    </Stack>
  );
}
