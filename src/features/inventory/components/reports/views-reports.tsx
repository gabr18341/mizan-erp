// The inventory report screens (T003 9c): one server view shared by the page and the design preview. Composed only from shared components.
// Cost confidentiality: cost columns, totals and labels are rendered only when the view carries cost (toView keeps them only for a member
// with inventory.cost.view AND when the RPC returned them); the cost words come from the server-only namespace inventoryCost.reports and
// are read only then. Nothing here sums a figure: totals are the RPC's (over the whole filtered set, not a capped page).
import { getTranslations } from "next-intl/server";
import type { ReactNode } from "react";
import { Alert, PageState } from "@/components/ui/Alert";
import { Amount } from "@/components/ui/Amount";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import type { Column } from "@/components/ui/DataTable";
import { DateFilter } from "@/components/ui/DateFilter";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { Form } from "@/components/ui/Form";
import { Checkbox, CodeInput, HiddenInput, NumberInput, Select } from "@/components/ui/inputs";
import { Columns, FilterBar, NoPrint, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { DescriptionList } from "@/components/ui/List";
import { Pagination } from "@/components/ui/Pagination";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintReportHeader } from "@/components/ui/PrintDocument";
import type { PrintTerm } from "@/components/ui/PrintDocument";
import type { Letterhead } from "@/components/print-letterhead";
import { Restricted } from "@/components/ui/Restricted";
import { SearchSelectField } from "@/components/ui/SearchSelectField";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { EmptyState, LoadingState } from "@/components/ui/states";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { fmtRate } from "@/features/accounting/components/format-lite";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import { categoryOptions } from "@/lib/inventory/category-tree";
import { REPORT_DEFS, WRITE_OFF_REASONS, changeHref, changeWord, reportsFor } from "@/lib/inventory/reports";
import type { InventoryReport, ReportQuery, ReportView } from "@/lib/inventory/reports";
import { receiptsHref } from "@/lib/inventory/receipts";
import { slipHref, slipId } from "@/lib/inventory/slips";
import type { CategoryRow } from "@/types/inventory";
import type { WarehouseOption } from "@/types/stock";
import { fmtIsoDate, fmtNum, fmtWhen, nameOf, unbroken } from "../stock/stock-format";

/** What a report screen needs besides the answer. */
export type ReportScreenCtx = {
  companyId: string; companyName: string; locale: string; costView: boolean;
  /** the shell's current branch (?branch=, R42) and how the scope reads ("الفرع الرئيسي", "كل فروعك", "كل الفروع (الشركة كلها)") */
  branchId: string | null; scopeLabel: string;
  /** the page's own path and its search params as a query string (the GET form's state) */
  path: string; search: string;
  /** T013: may read what was bought and has not arrived: another report than our own transfers on the way */ unreceived?: boolean;
};
export type ReportRead =
  | { status: "ok"; view: ReportView; item: { code: string; nameAr: string; nameEn: string | null } | null; capped: boolean }
  | { status: "restricted" } | { status: "needItem" } | { status: "itemNotFound"; code: string } | { status: "error"; message: string };

type T = Awaited<ReturnType<typeof getTranslations<"inventoryReports">>>;
type TC = Awaited<ReturnType<typeof getTranslations<"inventoryCost.reports">>>;

/** A quantity: grouped, its own decimals only, left-to-right inside Arabic text. */
const Q = ({ v }: { v: string }) => <Text variant="num" as="span">{fmtRate(v)}</Text>;
/** Money with two decimals (Amount: SDG, left-to-right). */
const money = (v: string) => {
  const s = fmtRate(v);
  const [i, f = ""] = s.split(".");
  return `${i}.${(f + "00").slice(0, 2)}`;
};
/** an average to four decimals (T013 PR 5b) */
const avg4 = (v: string) => fmtRate(unitsToFixed(parseUnits(v, 4) ?? BigInt(0), 4));
const M = ({ v }: { v: string }) => <Amount value={money(v)} />;
const code = (c: string) => <Text variant="code" as="span">{unbroken(c)}</Text>;
/** an item's name and code as one value on one line (screenshot review: one cell, not two stacked boxes) */
const nameCode = (name: string, c: string) => <Text as="span">{name} {code(c)}</Text>;
/** a quantity with its unit as ONE value, so a phone card never puts the unit in the label column (minor 10) */
const QU = ({ v, unit }: { v: string; unit: string }) => <Text as="span"><Q v={v} /> {unit}</Text>;
const reasonKey = (r: string) => (r === "expired" ? "expiredReason" : r);

// ====================================================================== the hub
export async function ReportsHubView({ ctx }: { ctx: ReportScreenCtx }) {
  const [t, tc] = await Promise.all([getTranslations("inventoryReports"), ctx.costView ? getTranslations("inventoryCost.reports") : Promise.resolve(null)]);
  const kinds = reportsFor(ctx.costView);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <Columns>
        {kinds.map((k) => (
          <Card key={k}>
            <Stack>
              <Heading><Link href={hrefWithBranch(`/${ctx.companyId}/inventory/reports/${k}`, ctx.branchId)}>{k === "valuation" && tc ? tc("valuationTitle") : t(`kinds.${k}.title`)}</Link></Heading>
              <Text>{t(`kinds.${k}.desc`)}</Text>
            </Stack>
          </Card>
        ))}
      </Columns>
    </Stack>
  );
}

// ====================================================================== one report
export async function ReportScreenView({ kind, ctx, query, errors, raw = {}, read, warehouses, categories, brands = [], nextHref, firstHref, csvHref, keepReturn = null, letterhead }: {
  kind: InventoryReport; ctx: ReportScreenCtx; query: ReportQuery; errors: Record<string, string>; read: ReportRead | null;
  /** the text of each refused filter value (queryFromSearch), shown again in its field with the error */
  raw?: Record<string, string>;
  warehouses: WarehouseOption[]; categories: CategoryRow[]; nextHref: string | null; firstHref: string | null; csvHref: string;
  /** T009: the brands in use; none = no such filter */
  brands?: string[];
  /** the way back of a page opened by a fix link (nav N3): kept by the filter form */
  keepReturn?: string | null;
  /** unified printing: the company's letterhead (identity and logo) at the top of the printed report */
  letterhead: Letterhead;
}) {
  const [t, tc, tp] = await Promise.all([getTranslations("inventoryReports"), ctx.costView ? getTranslations("inventoryCost.reports") : Promise.resolve(null),
    getTranslations("printDoc")]);
  const title = kind === "valuation" && tc ? tc("valuationTitle") : t(`kinds.${kind}.title`);
  // the valuation for a member without inventory.cost.view: no filter, no export, no read (owner decision)
  if (read?.status === "restricted") {
    return (
      <Stack gap="lg">
        <PageHeader eyebrow={t("title")} title={t(`kinds.${kind}.title`)} />
        <Restricted title={t(`kinds.${kind}.title`)}>{t("states.restricted")}</Restricted>
      </Stack>
    );
  }
  const printedAt = fmtWhen(new Date().toISOString()) ?? "";
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("title")} title={title} intro={t(`kinds.${kind}.desc`)} noPrint />
      <Filters keepReturn={keepReturn} kind={kind} ctx={ctx} query={query} errors={errors} raw={raw} warehouses={warehouses} categories={categories} brands={brands} csvHref={csvHref} t={t}
        csvEnabled={read?.status === "ok"} />
      {errors.after ? <Alert tone="warning" action={firstHref ? <Link href={firstHref}>{t("states.first")}</Link> : undefined}>{t("states.badAfter")}</Alert> : null}
      {read === null ? null : read.status === "needItem" ? <EmptyState>{t("filters.needItem")}</EmptyState>
        : read.status === "itemNotFound" ? <Alert tone="warning">{t("filters.itemNotFound", { code: read.code })}</Alert>
        : read.status === "error" ? <PageState tone="error">{read.message}</PageState>
        : read.status === "ok" ? <Body oneWarehouse={!!query.warehouseId} view={read.view} ctx={ctx} t={t} tc={tc} item={read.item} warehouses={warehouses} /> : null}
      {read?.status === "ok" && REPORT_DEFS[kind].paged ? <Row noPrint><Pagination label={t("states.pages")} firstHref={firstHref} nextHref={nextHref} firstLabel={t("states.first")} nextLabel={t("states.next")} /></Row> : null}
      <PrintReportHeader {...letterhead} title={title} scope={[...printScope(t, tp("period"), ctx, query, read, warehouses, categories), ...(nextHref || firstHref ? [{ term: tp("part"), value: tp("partValue") }] : []), { term: tp("printedAt"), value: <bdi dir="ltr">{printedAt}</bdi> }]} />
    </Stack>
  );
}

/** The loading state of a report page (its Suspense fallback). */
export async function ReportLoadingView() {
  const t = await getTranslations("inventoryReports");
  return <LoadingState>{t("states.loading")}</LoadingState>;
}

/** The scope of a printed report (unified printing): the branch, the period the answer covers, and each filter the person chose. */
function printScope(t: T, period: string, ctx: ReportScreenCtx, q: ReportQuery, read: ReportRead | null, warehouses: WarehouseOption[], categories: CategoryRow[]): PrintTerm[] {
  const items: PrintTerm[] = [{ term: t("filters.branch"), value: <bdi>{ctx.scopeLabel}</bdi> }];
  if (read?.status === "ok" && "from" in read.view && read.view.from) {
    items.push({ term: period, value: <bdi dir="ltr">{`${fmtIsoDate(read.view.from)} – ${fmtIsoDate(read.view.to)}`}</bdi> });
  }
  const wh = q.warehouseId ? warehouses.find((w) => w.id === q.warehouseId) : undefined;
  if (wh) items.push({ term: t("filters.warehouse"), value: <bdi>{nameOf(wh, ctx.locale)}</bdi> });
  const cat = q.categoryId ? categories.find((c) => c.id === q.categoryId) : undefined;
  if (cat) items.push({ term: t("filters.category"), value: <bdi>{nameOf(cat, ctx.locale)}</bdi> });
  if (q.brand) items.push({ term: t("filters.brand"), value: <bdi>{q.brand}</bdi> });
  if (q.reason && (WRITE_OFF_REASONS as readonly string[]).includes(q.reason)) items.push({ term: t("filters.reason"), value: t(`values.${reasonKey(q.reason)}`) });
  if (q.itemCode) items.push({ term: t("filters.item"), value: <bdi dir="ltr">{unbroken(q.itemCode)}</bdi> });
  return items;
}

// ---------------------------------------------------------------------- filters: a plain GET form (works before JavaScript; the URL is the state)
function Filters({ keepReturn, kind, ctx, query, errors, raw, warehouses, categories, brands, csvHref, csvEnabled, t }: {
  keepReturn?: string | null;
  kind: InventoryReport; ctx: ReportScreenCtx; query: ReportQuery; errors: Record<string, string>; raw: Record<string, string>; warehouses: WarehouseOption[]; categories: CategoryRow[]; brands: string[];
  csvHref: string; csvEnabled: boolean; t: T;
}) {
  const f = REPORT_DEFS[kind].filters;
  const err = (k: string) => (errors[k] === "not_in_list" ? t(k === "warehouse" ? "filters.warehouseNotInList" : "filters.notInList") : errors[k] ? t("filters.invalid") : undefined);
  const scoped = ctx.branchId ? warehouses.filter((w) => w.branchId === ctx.branchId) : warehouses;
  // a refused choice stays selected (its own option, named when it is known) so the person sees what was refused
  const refused = (k: "warehouse" | "category", v: string | undefined) => (errors[k] ? (raw[k] ?? v) : undefined);
  const badWh = refused("warehouse", query.warehouseId);
  const badCat = refused("category", query.categoryId);
  const whLabel = (w: WarehouseOption) => (w.isActive === false ? t("filters.warehouseInactive", { name: nameOf(w, ctx.locale) }) : nameOf(w, ctx.locale));
  return (
    <NoPrint>
    <Card>
      {/* keyed on the URL: a new search (Back, a link) starts the fields from the URL again */}
      <Form key={ctx.search} action={ctx.path}>
        {ctx.branchId ? <HiddenInput name="branch" value={ctx.branchId} /> : null}
        {keepReturn ? <HiddenInput name="return" value={keepReturn} /> : null}
        <DescriptionList items={[{ term: t("filters.branch"), value: <><Text as="span" testId="report-scope">{ctx.scopeLabel}</Text> <Text variant="meta" as="span">{t("filters.branchHint")}</Text></> }]} />
        <FilterBar dates={f.includes("from") || f.includes("to")}>
          {f.includes("item") ? (
            <CodeInput label={t("filters.item")} name="item" defaultValue={query.itemCode ?? ""} maxLength={60} required={REPORT_DEFS[kind].itemRequired} />
          ) : null}
          {f.includes("warehouse") ? (
            <SearchSelectField label={t("filters.warehouse")} name="warehouse" defaultValue={badWh ?? query.warehouseId ?? ""} error={err("warehouse")}
              placeholder={t("filters.warehouseAll")} clearable
              options={[
                ...scoped.map((w) => ({ value: w.id, label: whLabel(w) })),
                ...(badWh !== undefined && !scoped.some((w) => w.id === badWh) ? [{ value: badWh, label: (() => { const w = warehouses.find((x) => x.id === badWh); return w ? nameOf(w, ctx.locale) : badWh; })() }] : []),
              ]} />
          ) : null}
          {f.includes("category") ? (
            <SearchSelectField label={t("filters.category")} name="category" defaultValue={badCat ?? query.categoryId ?? ""} error={err("category")}
              placeholder={t("filters.categoryAll")} clearable
              options={[
                ...categoryOptions(categories, ctx.locale),
                ...(badCat !== undefined && !categories.some((c) => c.id === badCat) ? [{ value: badCat, label: badCat }] : []),
              ]} />
          ) : null}
          {f.includes("brand") && (brands.length > 0 || query.brand || errors.brand) ? (
            <SearchSelectField label={t("filters.brand")} name="brand" defaultValue={query.brand ?? ""} error={err("brand")} placeholder={t("filters.brandAll")} clearable
              options={[...brands, ...(query.brand && !brands.includes(query.brand) ? [query.brand] : [])].map((b) => ({ value: b, label: b }))} />
          ) : null}
          {f.includes("from") ? <DateFilter label={t("filters.from")} name="from" defaultValue={query.from ?? ""} defaultText={raw.from} error={err("from")} /> : null}
          {f.includes("to") ? <DateFilter label={t("filters.to")} name="to" defaultValue={query.to ?? ""} defaultText={raw.to} error={err("to")} /> : null}
          {f.includes("days") ? (
            <NumberInput integer label={t("filters.days")} name="days" defaultValue={raw.days ?? (query.days === undefined ? "" : String(query.days))} error={err("days")} />
          ) : null}
          {f.includes("reason") ? (
            <Select label={t("filters.reason")} name="reason" defaultValue={raw.reason ?? query.reason ?? ""} error={err("reason")}>
              <option value="">{t("filters.reasonAll")}</option>
              {WRITE_OFF_REASONS.map((r) => <option key={r} value={r}>{t(`values.${reasonKey(r)}`)}</option>)}
              {raw.reason !== undefined ? <option value={raw.reason}>{raw.reason}</option> : null}
            </Select>
          ) : null}
        </FilterBar>
        {/* the hints in one line under the fields, so the fields of the bar stay aligned */}
        <Text variant="meta">{[
          f.includes("item") ? t(REPORT_DEFS[kind].itemRequired ? "filters.itemRequiredHint" : "filters.itemHint") : null,
          f.includes("category") ? `${t("filters.category")}: ${t("filters.categoryHint")}` : null,
          f.includes("from") ? t("filters.windowHint") : null,
          f.includes("days") ? (kind === "expiry" ? t("filters.daysExpiryHint") : t("filters.daysSlowHint")) : null,
        ].filter(Boolean).join(" ")}</Text>
        {f.includes("zero") ? <Checkbox label={t("filters.includeZero")} name="zero" value="1" defaultChecked={!!query.zero} /> : null}
        <Row noPrint>
          <Button type="submit" variant="primary">{t("filters.show")}</Button>
          {csvEnabled ? <DownloadLink href={csvHref} variant="button">{t("filters.csv")}</DownloadLink> : null}
          <PrintAction label={t("filters.print")} />
        </Row>
      </Form>
    </Card>
    </NoPrint>
  );
}

// ---------------------------------------------------------------------- bodies
function Capped({ show, count, t, paged }: { show: boolean; count: number; t: T; paged?: boolean }) {
  return show ? <Alert tone="info">{t(paged ? "states.pagedCapped" : "states.capped", { count })}</Alert> : null;
}
/** Something of these rows is sold and not delivered (T012): only then do the lists say how much is reserved. */
const held = (rows: { reserved: string }[]) => rows.some((r) => r.reserved !== "0");

function Note({ children }: { children: ReactNode }) {
  return <Text variant="meta">{children}</Text>;
}

function Body({ view, ctx, t, tc, item, warehouses, oneWarehouse }: { /** the report is of one warehouse */ oneWarehouse: boolean; view: ReportView; ctx: ReportScreenCtx; t: T; tc: TC | null; warehouses: WarehouseOption[]; item: { code: string; nameAr: string; nameEn: string | null } | null }) {
  const col = (k: string) => t(`columns.${k}`);
  const empty = view.rows.length === 0 ? <EmptyState>{t(`empty.${view.kind}`)}</EmptyState> : null;
  const label = t(`kinds.${view.kind}.title`);
  switch (view.kind) {
    case "balances":
      return (
        <Stack>
          <Capped show={view.truncated} count={view.rows.length} t={t} paged />
          {empty ?? (
            <Card><DataTable label={label} rows={view.rows} rowKey={(r) => r.key} columns={[
              { key: "item", header: col("item"), kind: "name", cell: (r) => nameCode(r.name, r.code) },
              { key: "warehouse", header: col("warehouse"), cell: (r) => code(r.warehouse) },
              { key: "batch", header: col("batch"), cell: (r) => (r.batch ? <>{code(r.batch)}{r.expiry ? <Text variant="meta" as="span"> {fmtIsoDate(r.expiry)}</Text> : null}</> : "—") },
              { key: "qty", header: col("qty"), kind: "num", cell: (r) => <QU v={r.qty} unit={r.baseUnit} /> },
              { key: "display", header: col("displayQty"), kind: "num", cell: (r) => <QU v={r.displayQty} unit={r.displayUnit} /> },
              { key: "reserved", header: col("reserved"), kind: "num", cell: (r) => <Q v={r.reserved} /> },
              { key: "available", header: col("available"), kind: "num", cell: (r) => <Q v={r.available} /> },
            ]} /></Card>
          )}
          <Note>{t("notes.three")}</Note>
        </Stack>
      );
    case "valuation":
      if (!tc) return null;
      return (
        <Stack>
          <Alert tone="info">{tc("now")} {view.exact ? tc("exact") : tc("approx")}</Alert>
          <Capped show={view.truncated} count={view.rows.length} t={t} paged />
          {empty ?? (
            <Card><DataTable label={tc("valuationTitle")} rows={view.rows} rowKey={(r) => r.key}
              footer={{ item: t("totals.items", { count: view.totals.items }), value: <M v={view.totals.value} /> }}
              columns={[
                { key: "item", header: col("item"), kind: "name", cell: (r) => nameCode(r.name, r.code) },
                { key: "qty", header: col("qty"), kind: "num", cell: (r) => <Q v={r.qty} /> },
                { key: "reserved", header: col("reserved"), kind: "num", hidden: !held(view.rows), cell: (r) => <Q v={r.reserved} /> },
                { key: "available", header: col("available"), kind: "num", hidden: !held(view.rows), cell: (r) => <Q v={r.available} /> },
                { key: "avg", header: tc("avgCost"), kind: "num", cell: (r) => <Amount value={fmtRate(r.avgCost)} /> },
                { key: "value", header: tc("value"), kind: "num", cell: (r) => <M v={r.value} /> },
              ]} /></Card>
          )}
          {view.totals.inTransit !== null ? <Note>{tc.rich("inTransitValue", { value: () => <M v={view.totals.inTransit!} /> })}</Note> : null}
          {view.totals.reserved !== null && Number(view.totals.reserved) !== 0 ? <Note>{tc.rich("reservedValue", { value: () => <M v={view.totals.reserved!} /> })}</Note> : null}
          {view.totals.purchases !== null && Number(view.totals.purchases) !== 0 ? <Note>{tc.rich("purchasesInTransitValue", { value: () => <M v={view.totals.purchases!} /> })}</Note> : null}
        </Stack>
      );
    case "item-card": {
      const cost = view.costVisible && tc;
      // T011: each move leads to its slip (its document, its warehouse, its direction)
      const wh = Object.fromEntries(warehouses.map((w) => [w.code, w.id]));
      const slipOf = (r: (typeof view.rows)[number]) => (r.sourceId && wh[r.warehouse]
        ? hrefWithBranch(slipHref(ctx.companyId, slipId({ sourceType: r.sourceType, sourceId: r.sourceId, warehouseId: wh[r.warehouse], direction: r.qty.startsWith("-") ? "out" : "in" })), ctx.branchId) : null);
      const moveWord = (r: (typeof view.rows)[number]) => (t.has(`moveTypes.${r.moveType}`) ? t(`moveTypes.${r.moveType}`) : r.moveType);
      const columns: Column<(typeof view.rows)[number]>[] = [
        { key: "date", header: col("date"), cell: (r) => fmtWhen(r.date) ?? "" },
        { key: "move", header: col("moveType"), kind: "name", cell: (r) => { const to = slipOf(r); return to ? <Link href={to}>{moveWord(r)}</Link> : moveWord(r); } },
        { key: "warehouse", header: col("warehouse"), cell: (r) => code(r.warehouse) },
        { key: "batch", header: col("batch"), cell: (r) => (r.batch ? code(r.batch) : "—") },
        { key: "qty", header: col("qty"), kind: "num", cell: (r) => <Q v={r.qty} /> },
        { key: "balance", header: col("balance"), kind: "num", cell: (r) => <Q v={r.balance} /> },
        // the cost columns exist only for a member who may see cost and when the RPC returned them (never empty or zero for others)
        { key: "amount", header: cost ? tc("costAmount") : "", kind: "num", hidden: !cost, cell: (r) => (r.cost?.amount ? <M v={r.cost.amount} /> : "—") },
        { key: "diff", header: cost ? tc("costDiff") : "", kind: "num", hidden: !cost, cell: (r) => (r.cost?.diff ? <M v={r.cost.diff} /> : "—") },
      ];
      return (
        <Stack>
          <Card>
            <DescriptionList items={[
              { term: col("item"), value: <>{item ? nameOf({ nameAr: item.nameAr, nameEn: item.nameEn }, ctx.locale) : view.item.name} {code(view.item.code)}</> },
              { term: col("baseUnit"), value: view.item.baseUnit },
              // the period the server used (empty date fields: the fiscal year's start to today), on screen too (minor 4)
              ...(view.from ? [{ term: col("period"), value: t("window", { from: fmtIsoDate(view.from), to: fmtIsoDate(view.to) }) }] : []),
              { term: t("totals.opening"), value: <Q v={view.opening} /> },
              { term: t("totals.in"), value: <Q v={view.totals.in} /> },
              { term: t("totals.out"), value: <Q v={view.totals.out} /> },
              { term: t("totals.closing"), value: <Q v={view.totals.closing} /> },
              // T012: the balance of this moment, and how much of it is sold and not delivered
              ...(view.now ? [{ term: t("totals.now"), value: t("totals.nowThree", { physical: fmtNum(view.now.physical), reserved: fmtNum(view.now.reserved), available: fmtNum(view.now.available) }) }] : []),
            ]} />
          </Card>
          <Capped show={view.truncated} count={view.rows.length} t={t} paged />
          {empty ?? <Card><DataTable label={label} rows={view.rows} rowKey={(r) => r.key} columns={columns} /></Card>}
          {cost && view.changes.length > 0 ? (
            <Card>
              <Stack>
                <Heading>{tc("changes")}</Heading>
                <DataTable label={tc("changes")} rows={view.changes.map((c, i) => ({ ...c, key: String(i) }))} rowKey={(c) => c.key} rowAttrs={(c) => ({ "data-testid": `change-${c.sourceType}` })} columns={[
                  { key: "date", header: tc("changeDate"), cell: (c) => fmtIsoDate(c.date) },
                  { key: "what", header: tc("changeWhat"), kind: "name", cell: (c) => { const to = changeHref(ctx.companyId, c), word = tc(`change.${changeWord(c)}`, { number: c.number ?? "" }).trim(); return to ? <Link href={hrefWithBranch(to, ctx.branchId)}>{word}</Link> : word; } },
                  { key: "amount", header: tc("changeAmount"), kind: "num", cell: (c) => <M v={c.amount} /> },
                  { key: "before", header: tc("avgBefore"), kind: "num", cell: (c) => <Amount value={avg4(c.avgBefore)} /> },
                  { key: "after", header: tc("avgAfter"), kind: "num", cell: (c) => <Amount value={avg4(c.avgAfter)} /> },
                ]} />
                {oneWarehouse ? <Note>{tc("changeOne")}</Note> : null}
              </Stack>
            </Card>
          ) : null}
          <Note>{t("notes.baseUnit")}</Note>
        </Stack>
      );
    }
    case "low-stock":
      return (
        <Stack>
          <Note>{t("notes.lowItemLevel")}</Note>
          <Capped show={view.truncated} count={view.rows.length} t={t} />
          {empty ?? (
            <Card><DataTable label={label} rows={view.rows} rowKey={(r) => r.key} columns={[
              { key: "item", header: col("item"), kind: "name", cell: (r) => nameCode(r.name, r.code) },
              { key: "level", header: col("level"), cell: (r) => (r.level === "item" ? t("values.levelItem") : <Text as="span">{t("values.levelWarehouse")} {r.warehouse ? code(r.warehouse) : null}</Text>) },
              { key: "min", header: col("minStock"), kind: "num", cell: (r) => <Q v={r.min} /> },
              { key: "qty", header: col("available"), kind: "num", cell: (r) => <Q v={r.qty} /> },
              { key: "shortage", header: col("shortage"), kind: "num", cell: (r) => <Q v={r.shortage} /> },
            ]} /></Card>
          )}
        </Stack>
      );
    case "expiry":
      return (
        <Stack>
          <Capped show={view.truncated} count={view.rows.length} t={t} />
          {empty ?? (
            <Card><DataTable label={label} rows={view.rows} rowKey={(r) => r.key} rowState={(r) => (r.status === "expired" ? "bad" : undefined)} columns={[
              { key: "item", header: col("item"), kind: "name", cell: (r) => nameCode(r.name, r.code) },
              { key: "batch", header: col("batch"), cell: (r) => code(r.batch) },
              { key: "warehouse", header: col("warehouse"), cell: (r) => code(r.warehouse) },
              { key: "qty", header: col("qty"), kind: "num", cell: (r) => <Q v={r.qty} /> },
              { key: "expiry", header: col("expiry"), cell: (r) => fmtIsoDate(r.expiry) },
              { key: "status", header: col("status"), cell: (r) => <StatusBadge tone={r.status === "expired" ? "cancelled" : "draft"}>{t(`values.${r.status}`)}</StatusBadge> },
              { key: "left", header: col("daysLeft"), kind: "num", cell: (r) => (r.daysLeft < 0 ? t("values.daysAgo", { days: -r.daysLeft }) : t("values.daysLeft", { days: r.daysLeft })) },
            ]} /></Card>
          )}
        </Stack>
      );
    case "negative-stock":
      return (
        <Stack>
          <Note>{t("notes.negativeBatch")}</Note>
          <Capped show={view.truncated} count={view.rows.length} t={t} />
          {empty ?? (
            <Card><DataTable label={label} rows={view.rows} rowKey={(r) => r.key} columns={[
              { key: "item", header: col("item"), kind: "name", cell: (r) => nameCode(r.name, r.code) },
              { key: "warehouse", header: col("warehouse"), cell: (r) => code(r.warehouse) },
              { key: "batch", header: col("batch"), cell: (r) => (r.batch ? code(r.batch) : "—") },
              { key: "qty", header: col("qty"), kind: "num", cell: (r) => <Q v={r.qty} /> },
              { key: "wqty", header: col("warehouseQty"), kind: "num", cell: (r) => <Q v={r.warehouseQty} /> },
              { key: "reserved", header: col("reserved"), kind: "num", hidden: !held(view.rows), cell: (r) => <Q v={r.reserved} /> },
              { key: "available", header: col("available"), kind: "num", hidden: !held(view.rows), cell: (r) => <Q v={r.available} /> },
            ]} /></Card>
          )}
        </Stack>
      );
    case "in-transit":
      return (
        <Stack>
          {ctx.unreceived ? <Row><Button variant="ghost" href={hrefWithBranch(receiptsHref(ctx.companyId), ctx.branchId)}>{t("toUnreceived")}</Button></Row> : null}
          <Capped show={view.truncated} count={view.rows.length} t={t} />
          {empty ?? (
            <>
              <Card><DataTable label={label} rows={view.rows} rowKey={(r) => r.key} columns={[
                { key: "number", header: col("number"), kind: "name", cell: (r) => code(r.number) },
                { key: "from", header: col("from"), cell: (r) => code(r.from) },
                { key: "to", header: col("to"), cell: (r) => code(r.to) },
                { key: "sent", header: col("sentAt"), cell: (r) => fmtWhen(r.sentAt) ?? "" },
                { key: "days", header: col("daysInTransit"), kind: "num", cell: (r) => t("values.daysLeft", { days: r.days }) },
                { key: "lines", header: col("lines"), cell: (r) => <Stack>{r.lines.map((l, i) => <Text key={i} as="span">{l.name} {code(l.code)}{l.batch ? <> · {code(l.batch)}</> : null} · <Q v={l.qty} /></Text>)}</Stack> },
              ]} /></Card>
              <Card>
                <Stack>
                  <Heading>{t("totals.byItem")}</Heading>
                  <Note>{t("notes.transitItems")}</Note>
                  <DataTable label={t("totals.byItem")} rows={view.items} rowKey={(r) => r.code} columns={[
                    { key: "item", header: col("item"), kind: "name", cell: (r) => nameCode(r.name, r.code) },
                    { key: "qty", header: col("qty"), kind: "num", cell: (r) => <Q v={r.qty} /> },
                  ]} />
                </Stack>
              </Card>
            </>
          )}
          <Note>{t("notes.baseUnit")}</Note>
        </Stack>
      );
    case "slow-moving":
      return (
        <Stack>
          <Note>{t("notes.slowSales")}</Note>
          <Capped show={view.truncated} count={view.rows.length} t={t} />
          {empty ?? (
            <Card><DataTable label={label} rows={view.rows} rowKey={(r) => r.key} columns={[
              { key: "item", header: col("item"), kind: "name", cell: (r) => nameCode(r.name, r.code) },
              { key: "qty", header: col("qty"), kind: "num", cell: (r) => <Q v={r.qty} /> },
              { key: "last", header: col("lastSale"), cell: (r) => (r.lastSale ? fmtIsoDate(r.lastSale) : t("values.neverSold")) },
              { key: "since", header: col("daysSince"), kind: "num", cell: (r) => (r.daysSince === null ? "—" : t("values.daysLeft", { days: r.daysSince })) },
            ]} /></Card>
          )}
        </Stack>
      );
    case "count-differences": {
      const cost = view.costVisible && tc;
      return (
        <Stack>
          <Note>{t("notes.countWindow")}</Note>
          <Card><DescriptionList items={[
            { term: t("totals.gainsShort"), value: t("totals.gains", { count: view.totals.gains }) },
            { term: t("totals.lossesShort"), value: t("totals.losses", { count: view.totals.losses }) },
            ...(cost && view.totals.netValue !== undefined ? [
              { term: tc("gainValue"), value: <M v={view.totals.gainValue ?? "0"} /> },
              { term: tc("lossValue"), value: <M v={view.totals.lossValue ?? "0"} /> },
              { term: tc("netValue"), value: <M v={view.totals.netValue} /> },
            ] : []),
          ]} /></Card>
          <Capped show={view.truncated} count={view.rows.length} t={t} />
          {empty ?? (
            <Card><DataTable label={label} rows={view.rows} rowKey={(r) => r.key} columns={[
              { key: "item", header: col("item"), kind: "name", cell: (r) => nameCode(r.name, r.code) },
              { key: "number", header: col("number"), cell: (r) => <Stack>{code(r.number)}<Text variant="meta" as="span">{fmtWhen(r.postedAt)}</Text></Stack> },
              { key: "warehouse", header: col("warehouse"), cell: (r) => <Stack>{code(r.warehouse)}{r.batch ? code(r.batch) : null}</Stack> },
              { key: "book", header: col("book"), kind: "num", cell: (r) => <Q v={r.book} /> },
              { key: "after", header: col("movesAfter"), kind: "num", cell: (r) => <Q v={r.movesAfter} /> },
              { key: "counted", header: col("counted"), kind: "num", cell: (r) => <Q v={r.counted} /> },
              { key: "diff", header: col("diff"), kind: "num", cell: (r) => <StatusBadge tone={r.status === "gain" ? "posted" : "cancelled"}>{t(`values.${r.status}`)} <Q v={r.diff} /></StatusBadge> },
              { key: "value", header: cost ? tc("value") : "", kind: "num", hidden: !cost, cell: (r) => (r.cost ? <M v={r.cost.value} /> : "—") },
            ]} /></Card>
          )}
        </Stack>
      );
    }
    case "write-offs": {
      const cost = view.costVisible && tc;
      return (
        <Stack>
          <Card><DescriptionList items={[
            { term: t("columns.writtenOff"), value: t("totals.writtenOff", { count: view.totals.writtenOff }) },
            { term: t("columns.reversed"), value: t("totals.reversed", { count: view.totals.reversed }) },
            ...(cost && view.totals.value !== undefined ? [{ term: tc("woValue"), value: <M v={view.totals.value} /> }] : []),
          ]} /></Card>
          {view.totals.byReason.length ? (
            <Card>
              <Stack>
                <Heading>{t("totals.byReason")}</Heading>
                <DataTable label={t("totals.byReason")} rows={view.totals.byReason} rowKey={(r) => r.reason} columns={[
                  { key: "reason", header: col("reason"), kind: "name", cell: (r) => t(`values.${reasonKey(r.reason)}`) },
                  { key: "wo", header: col("writtenOff"), kind: "num", cell: (r) => r.writtenOff },
                  { key: "rev", header: col("reversed"), kind: "num", cell: (r) => r.reversed },
                  { key: "value", header: cost ? tc("value") : "", kind: "num", hidden: !cost, cell: (r) => (r.value !== undefined ? <M v={r.value} /> : "—") },
                ]} />
              </Stack>
            </Card>
          ) : null}
          <Capped show={view.truncated} count={view.rows.length} t={t} />
          {empty ?? (
            <Card><DataTable label={label} rows={view.rows} rowKey={(r) => r.key} rowState={(r) => (r.kind === "reversal" ? "inactive" : undefined)} columns={[
              { key: "item", header: col("item"), kind: "name", cell: (r) => nameCode(r.name, r.code) },
              { key: "date", header: col("date"), cell: (r) => fmtIsoDate(r.date) },
              { key: "number", header: col("number"), cell: (r) => <Stack>{code(r.number)}<Text variant="meta" as="span">{t(`values.${r.kind}`)}</Text></Stack> },
              { key: "reason", header: col("reason"), cell: (r) => t(`values.${reasonKey(r.reason)}`) },
              { key: "warehouse", header: col("warehouse"), cell: (r) => <Stack>{code(r.warehouse)}{r.batch ? code(r.batch) : null}</Stack> },
              { key: "qty", header: col("qty"), kind: "num", cell: (r) => <Q v={r.qty} /> },
              { key: "pair", header: col("pairNumber"), cell: (r) => (r.pairNumber ? code(r.pairNumber) : "—") },
              { key: "value", header: cost ? tc("value") : "", kind: "num", hidden: !cost, cell: (r) => (r.value !== undefined ? <M v={r.value} /> : "—") },
            ]} /></Card>
          )}
          <Note>{t("notes.writeOffPair")}</Note>
        </Stack>
      );
    }
  }
}
