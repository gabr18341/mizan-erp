// «الأذون المخزنية» (T011): one list of everything that entered or left a warehouse (server view; the page reads, the design preview passes samples).
import { getTranslations } from "next-intl/server";
import type { ReactNode } from "react";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { Alert, PageState } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DateFilter } from "@/components/ui/DateFilter";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { Form } from "@/components/ui/Form";
import { CodeInput, HiddenInput, Select } from "@/components/ui/inputs";
import { FilterBar, Row, Stack } from "@/components/ui/layout";
import { Pagination } from "@/components/ui/Pagination";
import { SearchSelectField } from "@/components/ui/SearchSelectField";
import { PageHeader, Text } from "@/components/ui/text";
import type { BranchScope } from "@/lib/branch/list-scope";
import { slipHref } from "@/lib/inventory/slips";
import type { SlipFilterKey, SlipQuery } from "@/lib/inventory/slips";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { SLIP_DIRECTIONS, SLIP_SOURCES } from "@/types/slip";
import type { SlipList } from "@/types/slip";
import type { Person, WarehouseOption } from "@/types/stock";
import { fmtDay, fmtIsoDate, fmtNum, nameOf } from "../stock/stock-format";
import { KindBadge, SourceOf, link, slipWords } from "./slip-words";
import type { SlipCtx, SlipWords } from "./slip-words";

type Errors = Partial<Record<SlipFilterKey | "after", string>>;
export type SlipFilterState = { query: SlipQuery; errors: Errors; raw: Partial<Record<SlipFilterKey, string>>; filtered: boolean; /** the page's search, the key of the form */ search: string };

export async function SlipListView({ ctx, scope, list, problem, filters, warehouses, members, csvHref, nextHref, firstHref }: {
  ctx: SlipCtx; scope: BranchScope | null; /** null: nothing was read (a refused filter, or `problem`) */ list: SlipList | null; problem?: string | null;
  filters: SlipFilterState; warehouses: WarehouseOption[]; members: Person[]; /** the Excel file of this list; null when nothing was read */ csvHref: string | null; nextHref: string | null; firstHref: string | null;
}) {
  const w = await slipWords();
  const { t } = w;
  const cost = list?.costVisible ? await getTranslations("inventoryCost.reports") : null;
  const create = ctx.can.stockVoucher ? (
    <Row>
      <Button icon="fileIn" href={link(ctx, "inventory/receipt-vouchers/new")}>{t("newReceipt")}</Button>
      <Button icon="fileOut" href={link(ctx, "inventory/issue-vouchers/new")}>{t("newIssue")}</Button>
    </Row>
  ) : undefined;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} actions={create} />
      <BranchNote scope={scope} />
      <Filters ctx={ctx} w={w} state={filters} warehouses={warehouses} members={members} csvHref={csvHref} />
      {filters.errors.after ? <Alert tone="warning">{t("badAfter")}</Alert> : null}
      {list?.numberCut ? <Alert tone="info">{t("numberCut")}</Alert> : null}
      {problem ? <PageState tone="error">{problem}</PageState> : null}
      {list ? (
        <Card>
          <Stack>
            {list.from && list.to ? <Text variant="meta" testId="slips-period">{t("period", { from: fmtIsoDate(list.from), to: fmtIsoDate(list.to) })}</Text> : null}
            {list.rows.length === 0 ? <Empty scope={scope} filtered={filters.filtered} create={create}>{t(filters.filtered ? "emptyFiltered" : "empty")}</Empty> : (
              <DataTable label={t("title")} rows={list.rows} rowKey={(s) => s.id} rowAttrs={(s) => ({ "data-testid": `slip-${s.id}` })} columns={[
                { key: "date", header: t("columns.date"), cell: (s) => <bdi dir="ltr">{fmtDay(s.at)}</bdi> },
                { key: "kind", header: t("columns.kind"), cell: (s) => <KindBadge slip={s} w={w} /> },
                { key: "source", header: t("columns.source"), kind: "name", cell: (s) => <SourceOf slip={s} ctx={ctx} w={w} /> },
                { key: "warehouse", header: t("columns.warehouse"), cell: (s) => w.warehouse(s) },
                { key: "items", header: t("columns.items"), kind: "num", cell: (s) => s.items },
                // the column exists only when the answer carries values (inventory.cost.view)
                { key: "value", header: cost?.("value") ?? "", kind: "num", hidden: !cost, cell: (s) => (s.value === undefined ? "—" : <bdi dir="ltr">{fmtNum(s.value)}</bdi>) },
                { key: "by", header: t("columns.by"), cell: (s) => <bdi>{w.person(ctx, s)}</bdi> },
                { key: "open", header: t("columns.open"), kind: "actions", cell: (s) => <Button href={hrefWithBranch(slipHref(ctx.companyId, s.id), ctx.branch)}>{t(s.shift ? "openShift" : "open")}</Button> },
              ]} />
            )}
            <Pagination label={t("pages")} firstHref={firstHref} nextHref={nextHref} firstLabel={t("newest")} nextLabel={t("older")} />
          </Stack>
        </Card>
      ) : null}
    </Stack>
  );
}

const Empty = ({ scope, filtered, create, children }: { scope: BranchScope | null; filtered: boolean; create: ReactNode; children: ReactNode }) => (
  <BranchEmpty scope={scope} filtered={filtered} action={create}>{children}</BranchEmpty>
);

/** A plain GET form: it works before JavaScript, and the address is the state (the reports' filters do the same). */
function Filters({ ctx, w, state, warehouses, members, csvHref }: { ctx: SlipCtx; w: SlipWords; state: SlipFilterState; warehouses: WarehouseOption[]; members: Person[]; csvHref: string | null }) {
  const { t, locale } = w;
  const { query: q, errors, raw } = state;
  const person = (p: Person) => w.personName(p);
  const path = `/${ctx.companyId}/inventory/slips`;
  const kept = (value: string | undefined, options: { value: string; label: string }[]) => (value && !options.some((o) => o.value === value) ? [...options, { value, label: value }] : options);
  return (
    <Card>
      <Form key={state.search} action={path}>
        {ctx.branch ? <HiddenInput name="branch" value={ctx.branch} /> : null}
        <FilterBar dates>
          <Select label={t("filters.source")} name="source" defaultValue={q.source ?? ""} error={errors.source}>
            <option value="">{t("filters.allSources")}</option>
            {SLIP_SOURCES.map((s) => <option key={s} value={s}>{t(`source.${s}`)}</option>)}
          </Select>
          <CodeInput label={t("filters.number")} name="number" defaultValue={raw.number ?? q.number ?? ""} maxLength={60} error={errors.number} />
          <Select label={t("filters.direction")} name="direction" defaultValue={q.direction ?? ""} error={errors.direction}>
            <option value="">{t("filters.allDirections")}</option>
            {SLIP_DIRECTIONS.map((d) => <option key={d} value={d}>{t(`direction.${d}`)}</option>)}
          </Select>
          {warehouses.length > 1 || errors.warehouse ? (
            <SearchSelectField label={t("filters.warehouse")} name="warehouse" defaultValue={raw.warehouse ?? q.warehouseId ?? ""} placeholder={t("filters.allWarehouses")} clearable error={errors.warehouse}
              options={kept(raw.warehouse ?? q.warehouseId, warehouses.map((x) => ({ value: x.id, label: x.isActive === false ? t("filters.stopped", { name: nameOf(x, locale) }) : nameOf(x, locale) })))} />
          ) : null}
          <CodeInput label={t("filters.item")} name="item" defaultValue={q.itemCode ?? ""} maxLength={60} error={errors.item} />
          <SearchSelectField label={t("filters.user")} name="user" defaultValue={raw.user ?? q.userId ?? ""} placeholder={t("filters.allUsers")} clearable error={errors.user}
            options={kept(raw.user ?? q.userId, members.map((p) => ({ value: p.userId, label: person(p) })))} />
          <DateFilter label={t("filters.from")} name="from" defaultValue={q.from ?? ""} defaultText={raw.from} error={errors.from} />
          <DateFilter label={t("filters.to")} name="to" defaultValue={q.to ?? ""} defaultText={raw.to} error={errors.to} />
        </FilterBar>
        <Text variant="meta">{t("filters.hint")}</Text>
        <Row>
          <Button type="submit" variant="primary">{t("filters.show")}</Button>
          {csvHref ? <DownloadLink href={csvHref} variant="button">{t("download")}</DownloadLink> : null}
          {state.filtered ? <Button variant="ghost" href={link(ctx, "inventory/slips")}>{t("filters.clear")}</Button> : null}
        </Row>
      </Form>
    </Card>
  );
}
