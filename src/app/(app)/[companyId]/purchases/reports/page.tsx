import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert, PageState } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { Form } from "@/components/ui/Form";
import { HiddenInput } from "@/components/ui/inputs";
import { Actions, FilterBar, NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintReportHeader } from "@/components/ui/PrintDocument";
import { reportScope } from "@/components/print-scope";
import { Restricted } from "@/components/ui/Restricted";
import { Tabs } from "@/components/ui/Tabs";
import { PageHeader } from "@/components/ui/text";
import { CsvDownload } from "@/features/purchases/components/CsvDownload";
import { moneyOn } from "@/lib/print/money";
import { qty } from "@/features/purchases/components/format";
import { partiesService } from "@/features/parties/service";
import { SupplierFilterFields } from "@/features/purchases/components/SupplierFilters";
import { supplierFilterQuery, supplierFilters } from "@/features/purchases/supplier-filter";
import { purchasesService } from "@/features/purchases/service";
import { RangeFilter } from "@/features/sales/components/RangeFilter";
import { countryName } from "@/lib/text/countries";
import { errorMessage } from "@/lib/actions/error-message";
import { filterPeriod } from "@/lib/inventory/reports";
import { branchKeep, currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import type { PurchasesSummaryGroup } from "@/types/purchases";
import { purchaseShell } from "../purchases-ctx";
import { getShell } from "../../shell-data";
import { IMPORT_EXPENSES_SHOWN, ImportExpenses } from "@/features/purchases/components/ImportExpenses";
import { todayIso } from "@/lib/date/dates";
import { hasPurchases, readsUnallocated } from "@/lib/nav/sections";
import { IMPORT_GROUPS, IMPORT_STATES } from "@/types/import-costs";
import type { ShellData, ShellPermissions } from "@/types/platform";
import { companyLetterhead } from "../../print-letterhead";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

const TABS = ["day", "supplier", "item", "aging"] as const;
/** The reports this member opens: «الاستيراد» by the rule of its RPC (T013 PR 5b). */
const tabsOf = (can: ShellPermissions) => [...(hasPurchases(can) ? TABS : []), ...(readsUnallocated(can) ? ["import" as const] : [])];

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
async function Reports(props: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([props.params, props.searchParams]);
  // who closes periods and sees costs, without a right of purchases, opens this tab and no other of the page
  const shell = await getShell(companyId);
  if (shell && readsUnallocated(shell.can) && (sp.group === "import" || !hasPurchases(shell.can))) return <ImportTab companyId={companyId} sp={sp} shell={shell} />;
  return <PurchaseTabs {...props} />;
}

async function ImportTab({ companyId, sp, shell }: { companyId: string; sp: Record<string, string | string[] | undefined>; shell: ShellData }) {
  const branch = currentBranchId(sp, shell.branches), period = filterPeriod(sp), base = `/${companyId}/purchases/reports`;
  const state = IMPORT_STATES.find((x) => x === sp.state) ?? "all", by = IMPORT_GROUPS.find((x) => x === sp.by) ?? "kind";
  const offset = typeof sp.offset === "string" && /^\d{1,6}$/.test(sp.offset) ? Number(sp.offset) : 0;
  const [t, terr, tc, letterhead, zone, res] = await Promise.all([getTranslations("purchases.reports"), getTranslations("errors"), getTranslations("inventoryCost.imports"), companyLetterhead(companyId), purchasesService.companyZone(companyId),
    period.blocked ? null : purchasesService.importExpenses(companyId, { from: period.from, to: period.to, branchIds: branch ? [branch] : undefined, state, groupBy: by, limit: IMPORT_EXPENSES_SHOWN, offset })]);
  const report = res?.ok ? res.data : null, query = new URLSearchParams({ ...period.params, ...branchKeep(branch) }).toString();
  const problem = period.inverted ? terr("form.from.after_to") : res && !res.ok ? errorMessage(terr, res) ?? t("failed") : null;
  const printed = await reportScope({ shell, branchIds: branch ? [branch] : undefined, from: period.from, to: period.to ?? todayIso(zone), part: !!report && report.totals.count > report.rows.length });
  const can = shell.can;
  return (
    <Stack gap="lg">
      <PageHeader noPrint title={t("title")} intro={t("intro")} actions={report ? <Actions><PrintAction label={t("print")} /></Actions> : undefined} />
      <NoPrint><RangeFilter action={base} period={period} keep={{ group: "import", state, by, ...branchKeep(branch) }} labels={{ from: t("from"), to: t("to"), apply: t("apply") }} /></NoPrint>
      <NoPrint><BranchNote scope={branchScope(shell, sp, base)} /></NoPrint>
      <Tabs label={t("groupLabel")} active="import" items={tabsOf(can).map((g) => ({ id: g, label: t(`group.${g}`), href: hrefWithBranch(`${base}?group=${g}${query && `&${query}`}`, branch) }))} />
      <ImportExpenses companyId={companyId} branch={branch} base={base} period={period.params} state={state} by={by} offset={offset} report={report} problem={problem} scope={branchScope(shell, sp, base)}
        sheets={!!(can.purchaseInvoice || can.purchaseOrder)} opens={{ journals: !!can.journal, vouchers: !!(can.vouchers || can.expense), bills: !!(can.purchaseInvoice || can.purchaseOrder) }} />
      {report ? <PrintReportHeader {...letterhead} title={`${t("title")} — ${t("group.import")}`} scope={printed} notice={tc("internal")} /> : null}
    </Stack>
  );
}

async function PurchaseTabs({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, () => true);
  if (refusal || !shell) return refusal;
  const t = await getTranslations("purchases.reports");
  const money = moneyOn((await getLocale()) === "en"); // the page's table is the printed one
  const tab = TABS.find((x) => x === sp.group) ?? "day";
  const branch = currentBranchId(sp, shell.branches);
  const period = filterPeriod(sp);
  const held = tab !== "aging" && period.blocked; // the aging is as of today: it has no period
  const range = { from: period.from, to: period.to, branchIds: branch ? [branch] : undefined };
  // T009: the two tabs that list suppliers may show one kind, country or category of them
  const listsSuppliers = tab === "supplier" || tab === "aging";
  const of = supplierFilters((k) => (listsSuppliers ? sp[k] : undefined)), ofQuery = supplierFilterQuery(of);
  const categories = listsSuppliers ? await partiesService.categories(companyId, "supplier") : [];
  const agingAllowed = !!(shell.can.purchasePayment || shell.can.suppliersManage);
  const [summary, aging, letterhead] = await Promise.all([
    tab === "aging" || held ? null : purchasesService.summary(companyId, { ...range, ...of, groupBy: tab as PurchasesSummaryGroup }),
    tab === "aging" && agingAllowed ? purchasesService.apAging(companyId, { branchIds: range.branchIds, ...of }) : null,
    companyLetterhead(companyId),
  ]);
  // unified printing: what the printed report covers, under the letterhead; the days are the answer's own (none on the aging: as of today)
  const answer = summary?.ok ? summary.data : null;
  const printed = await reportScope({ shell, branchIds: range.branchIds, from: tab === "aging" ? null : answer?.from ?? range.from, to: tab === "aging" ? null : answer?.to ?? range.to,
    part: !!(answer ?? aging)?.truncated });
  const base = `/${companyId}/purchases/reports`;
  const scope = branchScope(shell, sp, base);
  const carried = new URLSearchParams({ ...period.params, ...(branch ? { branch } : {}) }).toString(), query = carried && `&${carried}`;
  const ofKeep = { ...(of.kind ? { kind: of.kind } : {}), ...(of.country ? { country: of.country } : {}), ...(of.categoryId ? { category: of.categoryId } : {}) };
  const [ts, locale] = await Promise.all([getTranslations("purchases.suppliers"), getLocale()]);
  const category = categories.find((g) => g.id === of.categoryId);
  const ofNames = [of.kind ? ts(of.kind === "local" ? "kindLocal" : "kindImported") : "", of.country ? countryName(of.country, locale) : "", category ? (locale === "en" && category.nameEn ? category.nameEn : category.nameAr) : ""].filter(Boolean).join(" · ");
  const terr = await getTranslations("errors");
  let body;
  if (held && !period.inverted) body = null; // a refused date is said at its field
  else if (tab === "aging") {
    if (!agingAllowed) body = <Restricted title={t("group.aging")}>{t("agingWho")}</Restricted>;
    else if (!aging) body = <PageState tone="error">{t("failed")}</PageState>;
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
  } else if (!summary?.ok) body = <PageState tone="error">{period.inverted ? terr("form.from.after_to") : summary?.code === "VALIDATION_FAILED" ? errorMessage(terr, summary) : t("failed")}</PageState>;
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
      <PageHeader noPrint title={t("title")} intro={t("intro")} actions={held ? undefined : <Actions><PrintAction label={t("print")} /></Actions>} />
      <NoPrint>
        {tab !== "aging" ? <RangeFilter action={base} period={period} keep={{ group: tab, ...(branch ? { branch } : {}), ...ofKeep }}
          labels={{ from: t("from"), to: t("to"), apply: t("apply") }} /> : null}
      </NoPrint>
      {listsSuppliers ? (
        <NoPrint>
          <Card>
            <Form key={ofQuery} action={base}>
              {Object.entries({ group: tab, ...period.params, ...branchKeep(branch) }).map(([k, v]) => <HiddenInput key={k} name={k} value={v} />)}
              <FilterBar>
                <SupplierFilterFields value={of} categories={categories} />
                <Button type="submit">{t("apply")}</Button>
              </FilterBar>
            </Form>
          </Card>
        </NoPrint>
      ) : null}
      {ofQuery ? <Alert tone="info">{t("filtered", { what: ofNames })}</Alert> : null}
      <NoPrint><BranchNote scope={scope} /></NoPrint>
      <Tabs label={t("groupLabel")} active={tab} items={tabsOf(shell.can).map((g) => ({ id: g, label: t(`group.${g}`), href: hrefWithBranch(`${base}?group=${g}${query}`, branch) }))} />
      {body}
      {held ? null : <PrintReportHeader {...letterhead} title={`${t("title")} — ${t(`group.${tab}`)}`} scope={printed} />}
    </Stack>
  );
}
