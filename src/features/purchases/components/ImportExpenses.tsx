// «مصاريف الاستيراد» (T013 PR 5b): the tab «الاستيراد» of the purchases reports, drawn by the server. Cost: read by who sees costs and posts purchases or closes periods. Every total is the server's,
// of all the expenses, whatever the page. Its words are in the server-only namespace inventoryCost.
import { getLocale, getTranslations } from "next-intl/server";
import { BranchEmpty } from "@/components/BranchNote";
import { PageState } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { FactGrid } from "@/components/ui/FactGrid";
import { Form } from "@/components/ui/Form";
import { HiddenInput, Select } from "@/components/ui/inputs";
import { FilterBar, NoPrint, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { Heading, Text } from "@/components/ui/text";
import { branchKeep, hrefWithBranch } from "@/lib/branch/current-branch";
import type { BranchScope } from "@/lib/branch/list-scope";
import { moneyOn } from "@/lib/print/money";
import { IMPORT_GROUPS, IMPORT_STATES } from "@/types/import-costs";
import type { ImportExpenseRow, ImportExpensesReport, ImportGroup, ImportState } from "@/types/import-costs";
import { importGroupLabel, kindLabel } from "../cost-sheet";
import { expenseHref } from "./Distributions";
import type { OpensExpense } from "./Distributions";
import { day } from "./format";

export const IMPORT_EXPENSES_SHOWN = 200;
export async function ImportExpenses({ companyId, branch, base, period, state, by, offset, report, problem, scope, sheets, opens }: {
  companyId: string; branch: string | null; /** the page's address */ base: string; period: Record<string, string>; state: ImportState; by: ImportGroup; offset: number;
  /** null: not read; `problem` says why when no field does */ report: ImportExpensesReport | null; problem: string | null; scope: BranchScope | null;
  /** may open a purchase and its cost sheet: the others read a shipment's number alone */ sheets: boolean; opens: OpensExpense;
}) {
  const [t, te, locale] = await Promise.all([getTranslations("inventoryCost.imports"), getTranslations("exports"), getLocale()]);
  const en = locale === "en", pm = moneyOn(en), m = (v: number, currency?: "SDG" | "USD", testId?: string) => <bdi dir="ltr" data-testid={testId}>{pm(v, currency)}</bdi>;
  const at = (o: number) => hrefWithBranch(`${base}?${new URLSearchParams({ group: "import", ...period, state, by, ...(o > 0 ? { offset: String(o) } : {}) })}`, branch);
  const shipment = (i: { id: string | null; number: string | null }) => (!i.id ? t("hidden") : sheets ? <Link href={hrefWithBranch(`/${companyId}/purchases/invoices/${i.id}/cost`, branch)}><bdi dir="ltr">{i.number}</bdi></Link> : <bdi dir="ltr">{i.number}</bdi>);
  const number = (r: ImportExpenseRow) => {
    const href = expenseHref(companyId, r, opens), text = <Text variant="code">{r.documentNumber ?? r.number}</Text>;
    return <div>{href ? <Link href={hrefWithBranch(href, branch)}>{text}</Link> : text}{r.documentNumber ? <Text variant="meta">{t("entry")} <bdi dir="ltr">{r.number}</bdi></Text> : null}</div>;
  };
  const sums = report?.totals;
  return (
    <Stack>
      <Text variant="meta">{t("intro")}</Text>
      <NoPrint>
        <Card>
          <Form key={`${state}-${by}`} action={base}>
            {Object.entries({ group: "import", ...period, ...branchKeep(branch) }).map(([k, v]) => <HiddenInput key={k} name={k} value={v} />)}
            <FilterBar>
              <Select label={t("state")} name="state" defaultValue={state} options={IMPORT_STATES.map((v) => ({ value: v, label: t(`states.${v}`) }))} />
              <Select label={t("by")} name="by" defaultValue={by} options={IMPORT_GROUPS.map((v) => ({ value: v, label: t(`bys.${v}`) }))} />
              <Button type="submit">{(await getTranslations("purchases.reports"))("apply")}</Button>
              {report && report.rows.length > 0 ? <DownloadLink variant="button" href={`/api/purchases/export/import-expenses?${new URLSearchParams({ company: companyId, ...period, state, by, ...branchKeep(branch) })}`}>{te("download")}</DownloadLink> : null}
            </FilterBar>
          </Form>
        </Card>
      </NoPrint>
      {problem ? <PageState tone="error">{problem}</PageState> : !report || !sums ? null : sums.count === 0 ? <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty> : (
        <>
          <FactGrid columns={3} items={[
            { label: t("expenses"), icon: "wallet", value: m(sums.amount, "SDG", "imports-amount") }, { label: t("distributed"), icon: "swap", value: m(sums.distributed, "SDG", "imports-distributed") },
            { label: t("remaining"), icon: "clock", value: m(sums.remaining, "SDG", "imports-remaining"), tone: sums.remaining > 0 ? "warn" : undefined },
          ]} />
          <DataTable label={t(`bys.${by}`)} rows={report.groups} rowKey={(g) => g.key} rowAttrs={(g) => ({ "data-testid": `imports-by-${g.key}` })} columns={[
            { key: "key", header: t(`bys.${by}`), kind: "name", cell: (g) => (by === "invoice" && g.name ? shipment({ id: g.key, number: String(g.name) }) : <bdi>{importGroupLabel(g, by, en, t)}</bdi>) },
            { key: "amount", header: t("expenses"), kind: "num", cell: (g) => m(g.amount) }, { key: "distributed", header: t("distributed"), kind: "num", cell: (g) => m(g.distributed) },
            { key: "remaining", header: t("remaining"), kind: "num", cell: (g) => m(g.remaining) },
          ]} footer={{ key: t("total"), amount: m(sums.amount), distributed: m(sums.distributed), remaining: m(sums.remaining) }} />
          <Heading>{t("list")}</Heading>
          {sums.count > report.rows.length ? <Text>{t("partial", { shown: report.rows.length, count: sums.count })}</Text> : null}
          <DataTable label={t("list")} rows={report.rows} rowKey={(r) => r.journalLineId} rowAttrs={(r) => ({ "data-testid": `import-${r.documentNumber ?? r.number}` })} columns={[
            { key: "number", header: t("number"), kind: "name", cell: number },
            { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.date)}</bdi> },
            { key: "kind", header: t("kind"), cell: (r) => <bdi>{kindLabel(r.kind, en)}</bdi> },
            { key: "supplier", header: t("supplier"), cell: (r) => (r.supplier ? <bdi>{r.supplier.name}</bdi> : "—") },
            { key: "amount", header: t("amount"), kind: "num", cell: (r) => <div>{m(r.amount)}{r.currency === "USD" ? <Text variant="meta">{m(r.amountCurrency, "USD")}</Text> : null}</div> },
            { key: "distributed", header: t("distributed"), kind: "num", cell: (r) => m(r.distributed) },
            { key: "remaining", header: t("remaining"), kind: "num", cell: (r) => m(r.remaining) },
            { key: "shipments", header: t("shipments"), cell: (r) => (r.invoices.length === 0 ? "—" : <div>{r.invoices.map((i) => <Text key={i.id ?? "hidden"}>{shipment(i)} · {m(i.amount)}</Text>)}</div>) },
          ]} />
          <NoPrint>
            <Row>
              {offset > 0 ? <Button href={at(Math.max(0, offset - IMPORT_EXPENSES_SHOWN))}>{t("previous")}</Button> : null}
              {sums.count > offset + report.rows.length ? <Button href={at(offset + IMPORT_EXPENSES_SHOWN)}>{t("next")}</Button> : null}
            </Row>
          </NoPrint>
        </>
      )}
    </Stack>
  );
}
