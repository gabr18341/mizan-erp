import { partyRows } from "@/components/print-letterhead";
import { getLocale, getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert, PageState } from "@/components/ui/Alert";
import { DataTable } from "@/components/ui/DataTable";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { Pair } from "@/components/ui/Pair";
import { FactGrid } from "@/components/ui/FactGrid";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintReportHeader } from "@/components/ui/PrintDocument";
import { reportScope } from "@/components/print-scope";
import { companyLetterhead } from "../../../../print-letterhead";
import { PageHeader, Text } from "@/components/ui/text";
import { RangeFilter } from "@/features/sales/components/RangeFilter";
import { StatementShare } from "@/features/purchases/components/StatementShare";
import { purchaseMessage } from "@/features/purchases/components/purchase-errors";
import { day, money as appMoney } from "@/features/purchases/components/format";
import { moneyOn, paperCurrency } from "@/lib/print/money";
import { purchasesService } from "@/features/purchases/service";
import { withReturn } from "@/lib/nav/return-path";
import { filterPeriod } from "@/lib/inventory/reports";
import { purchaseShell } from "../../../purchases-ctx";
import { branchKeep, currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function StatementPage({ params, searchParams }: PageProps<"/[companyId]/purchases/suppliers/[id]/statement">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="report" />}>
      <Statement params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/**
 * «كشف حساب المورد» (supplier_statement, 20270120000002 D): what we owe him, movement by movement, in his currency; printable on A4 and a
 * phone, and sent on WhatsApp as a text (never a public link).
 */
async function Statement({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, () => true);
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const period = filterPeriod(sp);
  const [from, to] = [period.from ?? null, period.to ?? null];
  const [t, tp, te, tx, tPrint, supplier, res, letterhead] = await Promise.all([getTranslations("purchases.statement"), getTranslations("purchases.errors"), getTranslations("errors"), getTranslations("exports"),
    getTranslations("printDoc"), purchasesService.supplier(companyId, id), period.blocked ? null : purchasesService.statement(companyId, id, from, to), companyLetterhead(companyId)]);
  if (!supplier) notFound();
  const here = hrefWithBranch(withReturn(`/${companyId}/purchases/suppliers/${id}/statement`, null, { ...period.params }), currentBranchId(sp, shell.branches));
  const phoneHref = shell.can.suppliersManage ? hrefWithBranch(withReturn(`/${companyId}/purchases/suppliers/${id}`, here, { focus: "phone" }), currentBranchId(sp, shell.branches)) : null;
  const filter = <RangeFilter action={`/${companyId}/purchases/suppliers/${id}/statement`} period={period} keep={branchKeep(currentBranchId(sp, shell.branches))} labels={{ from: t("from"), to: t("to"), apply: t("apply") }} />;
  // nothing was read, or the database refused it: the filter stays, to correct the dates (a refused date is said at its field)
  if (!res || !res.ok) {
    const problem = res ? purchaseMessage(tp, te, res) : period.inverted ? te("form.from.after_to") : null;
    return (
      <Stack gap="lg">
        <PageHeader noPrint title={t("title", { name: supplier.name })} />
        <NoPrint>{filter}</NoPrint>
        {problem ? <PageState tone="error">{problem}</PageState> : null}
      </Stack>
    );
  }
  const st = res.data;
  const cur = st.currency;
  const en = (await getLocale()) === "en";
  const money = moneyOn(en); // the page's table is the printed one
  const what = (r: { description: string | null; source_type: string }) => r.description ?? (t.has(`source.${r.source_type}`) ? t(`source.${r.source_type}`) : t("source.other"));
  const last = st.rows.slice(-5).map((r) => t("smsLine", { date: day(r.entry_date), what: what(r), balance: appMoney(r.balance, cur) }));
  // the statement covers every branch he works on, whatever branch the shell shows (branch_scoped: not the whole account)
  const printed = await reportScope({ shell: { allBranches: !st.branch_scoped, branches: shell.branches }, from: st.from, to: st.to, period: true,
    extra: [{ term: tPrint("currency"), value: <bdi dir="ltr">{paperCurrency(cur, en)}</bdi> }], part: st.truncated });
  return (
    <Stack gap="lg">
      <PageHeader noPrint title={t("title", { name: supplier.name })} intro={st.from && st.to ? t("range", { from: day(st.from), to: day(st.to) }) : undefined}
        actions={(
          <Actions>
            <DownloadLink variant="button" href={`/api/purchases/export/supplier-statement?company=${companyId}&supplier=${id}${from ? `&from=${from}` : ""}${to ? `&to=${to}` : ""}`}>{tx("download")}</DownloadLink>
            <PrintAction label={t("print")} paper="a4" running={supplier.name} />
          </Actions>
        )} />
      <NoPrint>{filter}</NoPrint>
      <NoPrint>
        <StatementShare phone={supplier.phone} title={t("smsTitle", { name: supplier.name })} lines={last} phoneHref={phoneHref}
          balance={t("smsBalance", { amount: appMoney(st.closing_balance, cur), date: day(st.to ?? "") })} />
      </NoPrint>
      {st.branch_scoped ? <Alert tone="info">{t("branchScoped")}</Alert> : null}
      <FactGrid columns={3} items={[
        { label: t("opening"), icon: "layers", value: <bdi dir="ltr">{money(st.opening_balance, cur)}</bdi> },
        { label: t("movements"), icon: "swap", value: <Pair first={money(st.totals.credit, cur)} second={money(st.totals.debit, cur)} />, hint: t("movementsHint") },
        { label: t("closing"), icon: "wallet", value: <bdi dir="ltr" data-testid="statement-closing">{money(st.closing_balance, cur)}</bdi>, tone: st.closing_balance > 0 ? "warn" : "good" },
      ]} />
      {st.rows.length === 0 ? <Text>{t("empty")}</Text> : (
        <DataTable label={t("rows")} rows={st.rows} rowKey={(r) => `${r.entry_id}:${r.line_no}`} columns={[
          { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.entry_date)}</bdi> },
          { key: "what", header: t("what"), kind: "name", cell: (r) => <>{what(r)}{r.number ? <> · <bdi dir="ltr">{r.number}</bdi></> : null}</> },
          { key: "credit", header: t("credit"), kind: "num", cell: (r) => (r.credit ? <bdi dir="ltr">{money(r.credit, cur)}</bdi> : "") },
          { key: "debit", header: t("debit"), kind: "num", cell: (r) => (r.debit ? <bdi dir="ltr">{money(r.debit, cur)}</bdi> : "") },
          { key: "balance", header: t("balance"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.balance, cur)}</bdi> },
        ]} />
      )}
      {st.truncated ? <Alert tone="info">{t("truncated")}</Alert> : null}
      <PrintReportHeader {...letterhead} title={t("title", { name: supplier.name })} scope={printed} scopeTitle={tPrint("box.statement")}
        party={{ title: tPrint("box.supplier"), rows: partyRows(tPrint("sign.supplier"), { ...supplier, code: st.supplier.code, name: st.supplier.name }, { ...letterhead.labels, code: tPrint("code") }) }} />
    </Stack>
  );
}
