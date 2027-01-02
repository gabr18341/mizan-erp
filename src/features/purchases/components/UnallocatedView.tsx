// «مصاريف استيراد غير موزعة» (T013 PR 4a), drawn by the server. Every total is the server's, of all the rows, whatever the page or the search.
import { getLocale, getTranslations } from "next-intl/server";
import type { ReactNode } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { Form } from "@/components/ui/Form";
import { HiddenInput, TextInput } from "@/components/ui/inputs";
import { FilterBar, NoPrint, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { PageHeader, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { OpenExpense, UnallocatedReport } from "@/types/distributions";
import { CsvDownload } from "./CsvDownload";
import { expenseHref } from "./Distributions";
import type { OpensExpense } from "./Distributions";
import { day, money } from "./format";

export const UNALLOCATED_SHOWN = 200;
export async function UnallocatedView({ companyId, branch, report, problem, search, offset, opens, add }: { /** «سجّل مصروفًا», for who may */ add?: ReactNode; companyId: string; branch: string | null; report: UnallocatedReport | null; problem: string | null; search: string; offset: number; opens: OpensExpense }) {
  const [t, locale] = await Promise.all([getTranslations("purchases.unallocated"), getLocale()]);
  const path = `/${companyId}/purchases/unallocated`;
  const name = (e: OpenExpense) => (locale === "en" && e.nameEn ? e.nameEn : e.nameAr);
  const at = (o: number) => hrefWithBranch(`${path}?${new URLSearchParams({ ...(search ? { q: search } : {}), ...(o > 0 ? { offset: String(o) } : {}) })}`, branch);
  const part = report && report.found > report.rows.length ? t("partial", { shown: report.rows.length, found: report.found }) : null;
  const totals: [string, number][] = report ? [[t("remainingAll"), report.remaining], ...(report.other !== 0 ? [[t("otherShort"), report.other] as [string, number], [t("netShort"), report.net] as [string, number]] : [])] : [];
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      {add ? <NoPrint>{add}</NoPrint> : null}
      <NoPrint><Card>
        <Form action={path}>
          {branch ? <HiddenInput name="branch" value={branch} /> : null}
          <FilterBar><TextInput label={t("search")} name="q" defaultValue={search} maxLength={100} hint={t("searchHint")} /></FilterBar>
          <Row>
            <Button type="submit" variant="primary">{t("show")}</Button>
            <Button variant="ghost" href={hrefWithBranch(`/${companyId}/purchases/reports?group=import`, branch)}>{t("toReport")}</Button>
            {search ? <Button variant="ghost" href={hrefWithBranch(path, branch)}>{t("clear")}</Button> : null}
            {report && report.rows.length > 0 ? <CsvDownload fileName={`${t("file")}-${report.dateTo}.csv`} header={[t("date"), t("number"), t("kind"), t("branch"), t("description"), t("currency"), t("amountCurrency"), t("onAccount"), t("distributed"), t("remaining"), t("available")]}
              rows={[...report.rows.map((e) => [day(e.date), e.number, `${e.code} ${name(e)}`, e.branch, e.description ?? "", e.currency, e.amountCurrency, e.amount, e.distributed, e.remaining, e.available]),
                ...totals.map(([k, v]) => [k, "", "", "", "", "", "", "", "", v, ""]), ...(part ? [[part]] : []), ...(report.allBranches ? [] : [[t("branchesOnly")]])]} /> : null}
          </Row>
        </Form>
      </Card></NoPrint>
      {problem ? <Alert tone="warning">{problem}</Alert> : null}
      {report ? (
        <Card>
          <Stack>
            <Text variant="meta">{t("asOf", { date: day(report.dateTo) })}</Text>
            {!report.allBranches ? <Alert tone="info">{t("branchesOnly")}</Alert> : null}
            {part ? <Text>{part}</Text> : null}
            {report.rows.length === 0 ? <Text>{t(search ? "emptySearch" : "empty")}</Text> : (
              <DataTable label={t("title")} rows={report.rows} rowKey={(e) => e.journalLineId} rowAttrs={(e) => ({ "data-testid": `open-${e.number}` })} columns={[
                { key: "kind", header: t("kind"), kind: "name", cell: (e) => <div><bdi>{name(e)}</bdi>{e.description ? <Text variant="meta"><bdi>{e.description}</bdi></Text> : null}{e.tax > 0 ? <Text variant="meta">{t("taxApart", { tax: money(e.tax) })}</Text> : null}{e.available < e.remaining ? <Text variant="meta">{t("availableLess", { available: money(e.available) })}</Text> : null}</div> },
                { key: "date", header: t("date"), cell: (e) => <bdi dir="ltr">{day(e.date)}</bdi> },
                { key: "number", header: t("number"), cell: (e) => { const href = expenseHref(companyId, e, opens); return href ? <Link href={hrefWithBranch(href, branch)}><Text variant="code">{e.number}</Text></Link> : <Text variant="code">{e.number}</Text>; } },
                { key: "branch", header: t("branch"), cell: (e) => <bdi>{e.branch}</bdi> },
                { key: "amount", header: t("onAccount"), kind: "num", cell: (e) => <div><bdi dir="ltr">{money(e.amount)}</bdi>{e.currency === "USD" ? <Text variant="meta"><bdi dir="ltr">{money(e.amountCurrency, "USD")}</bdi></Text> : null}</div> },
                { key: "distributed", header: t("distributed"), kind: "num", cell: (e) => <bdi dir="ltr">{money(e.distributed)}</bdi> },
                { key: "remaining", header: t("remaining"), kind: "num", cell: (e) => <bdi dir="ltr">{money(e.remaining)}</bdi> },
              ]} />
            )}
            <Text testId="unallocated-remaining">{t("remainingLine", { count: report.count, remaining: money(report.remaining) })}</Text>
            {report.other !== 0 ? <><Text testId="unallocated-other">{t("other", { other: money(report.other) })}</Text><Text testId="unallocated-net">{t("net", { net: money(report.net) })}</Text></> : null}
            <Row>
              {offset > 0 ? <Button href={at(Math.max(0, offset - UNALLOCATED_SHOWN))}>{t("previous")}</Button> : null}
              {report.found > offset + report.rows.length ? <Button href={at(offset + UNALLOCATED_SHOWN)}>{t("next")}</Button> : null}
            </Row>
          </Stack>
        </Card>
      ) : null}
    </Stack>
  );
}
