// Server views of one stock document area: the page reads data (service), the design previews pass samples; both render these.
import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DocumentHeader } from "@/components/ui/DocumentHeader";
import type { TimelineStep } from "@/components/ui/DocumentHeader";
import { Link } from "@/components/ui/Link";
import { NoPrint, Row, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintDocument, PrintTable } from "@/components/ui/PrintDocument";
import type { Letterhead } from "@/components/print-letterhead";
import { Tabs } from "@/components/ui/Tabs";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { CategoryRow } from "@/types/inventory";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { CountDetail, CountReview, CountRow, DocNames, LateCount, WarehouseOption } from "@/types/stock";
import { CountCorrections } from "./CountCorrections";
import { CountSheet } from "./CountSheet";
import { LateSales } from "./LateSales";
import { StatusBadge } from "@/components/ui/StatusBadge";
import type { SheetLine } from "./CountSheet";
import { CountStart } from "./CountStart";
import { base, placeOf, warehouseRows, withBranch, covers, printItem, printBatch, printRunning, printTone, printTrail, words, step } from "./views-common";
import type { StockCtx } from "./views-common";
import { STOCK_LIST_CAP, listIsCapped, qtyDecimalsFor, statusTone } from "./stock-model";
import { fmtDay, fmtNum, itemLabel, nameOf, unitLabel, warehouseLabel, unbroken } from "./stock-format";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";

// ====================================================================== counts
export async function CountListView({ ctx, rows, names, categories, tab, late = [] }: { ctx: StockCtx; rows: CountRow[]; names: DocNames; categories: CategoryRow[]; tab: "open" | "done";
  /** posted counts that till sales made before the counting reached afterwards (the owner's, or the member's own) */ late?: LateCount[] }) {
  const [t, { locale, tc }] = await Promise.all([getTranslations("inventory.stock.counts"), words()]);
  const scopeText = (r: CountRow) => r.scope.kind === "all" ? t("scope.all") : r.scope.kind === "category"
    ? t("scope.categoryName", { name: (() => { const c = categories.find((x) => x.id === (r.scope as { categoryId: string }).categoryId); return c ? nameOf(c, locale) : "—"; })() })
    : t("scope.itemsCount", { count: r.scope.itemIds.length });
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")}
        actions={ctx.can.count ? <Button variant="primary" href={base(ctx, "counts/new")}>{t("new")}</Button> : undefined} />
      <BranchNote scope={ctx.scope ?? null} />
      <LateSales ctx={ctx} late={late} names={names} locale={locale} />
      <Tabs label={t("tabs.label")} active={tab} items={(["open", "done"] as const).map((id) => ({ id, label: t(`tabs.${id}`), href: hrefWithBranch(`/${ctx.companyId}/inventory/counts?tab=${id}`, ctx.branch) }))} />
      <Card>
        {rows.length === 0 ? <BranchEmpty scope={ctx.scope}>{tc("empty")}</BranchEmpty> : (
          <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} columns={[
            { key: "number", header: t("columns.number"), kind: "name", cell: (r) => <Link href={base(ctx, `counts/${r.id}`)}>{r.number}</Link> },
            { key: "warehouse", header: t("columns.warehouse"), cell: (r) => warehouseLabel(names, r.warehouseId, locale) },
            { key: "scope", header: t("columns.scope"), cell: scopeText },
            { key: "status", header: t("columns.status"), cell: (r) => <StatusBadge tone={statusTone("count", r.status)}>{t(`status.${r.status}`)}</StatusBadge> },
            { key: "date", header: t("columns.date"), cell: (r) => fmtDay(r.startedAt) },
          ]} />
        )}
        {listIsCapped(rows.length) ? <Text variant="meta" testId="list-capped">{tc("latestOnly", { count: STOCK_LIST_CAP })}</Text> : null}
      </Card>
    </Stack>
  );
}

export async function CountNewView({ ctx, warehouses, categories, defaultWarehouseId, chosen, preview }: {
  ctx: StockCtx; warehouses: WarehouseOption[]; categories: CategoryRow[]; defaultWarehouseId: string;
  /** «صحّح الجرد»: the items to count again, chosen already */ chosen?: { id: string; label: string }[]; preview?: Parameters<typeof CountStart>[0]["preview"];
}) {
  const t = await getTranslations("inventory.stock.counts");
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("newTitle")} />
      <CountStart key={chosen ? `${defaultWarehouseId}:${chosen.map((i) => i.id).join(",")}` : "new"} chosen={chosen} companyId={ctx.companyId} warehouses={warehouses} branchNames={ctx.branchNames} categories={categories} defaultWarehouseId={defaultWarehouseId} place={placeOf(ctx)} preview={preview} />
    </Stack>
  );
}

export async function CountDocView({ ctx, doc, names, categories, expectation, late = [], preview, letterhead }: {
  ctx: StockCtx; doc: CountDetail; names: DocNames; categories: CategoryRow[];
  /** At review (R46, T014): what the post will do of each counted line, and the tills to check (stockService.countReview). null: it could not be read. */
  expectation?: CountReview | null;
  /** posted: the till sales made before the counting that came after the post */
  late?: LateCount[];
  preview?: Parameters<typeof CountSheet>[0]["preview"];
  /** unified printing: the company's letterhead (identity and logo) on the printed count */
  letterhead: Letterhead;
}) {
  const [t, { locale, tc, who }, tp] = await Promise.all([getTranslations("inventory.stock.counts"), words(), getTranslations("printDoc")]);
  const timeline: TimelineStep[] = [step("started", t("steps.started"), names, doc.startedBy, doc.startedAt, ctx, who)];
  if (doc.submittedAt) timeline.push(step("submitted", t("steps.submitted"), names, doc.submittedBy, doc.submittedAt, ctx, who));
  if (doc.postedAt) timeline.push(step("posted", t("steps.posted"), names, doc.postedBy, doc.postedAt, ctx, who));
  if (doc.cancelledAt) timeline.push(step("cancelled", t("steps.cancelled"), names, doc.cancelledBy, doc.cancelledAt, ctx, who));
  const cat = doc.scope.kind === "category" ? categories.find((c) => c.id === (doc.scope as { categoryId: string }).categoryId) : undefined;
  const scope = doc.scope.kind === "all" ? t("scope.all") : doc.scope.kind === "category" ? t("scope.categoryName", { name: cat ? nameOf(cat, locale) : "—" }) : t("scope.itemsCount", { count: doc.scope.itemIds.length });
  const unit = (itemId: string) => unitLabel(names, names.items[itemId]?.baseUnitId, locale);
  const sheet: SheetLine[] = doc.lines.map((l) => ({
    key: `${l.itemId}:${l.batchId ?? ""}`, itemId: l.itemId, batchId: l.batchId, item: itemLabel(names, l.itemId, locale), code: names.items[l.itemId]?.code ?? "",
    batch: l.batchId ? names.batches[l.batchId]?.batchNo ?? null : null, unit: unit(l.itemId), decimals: qtyDecimalsFor({ isWeighed: !!names.items[l.itemId]?.isWeighed, baseUnitId: names.items[l.itemId]?.baseUnitId ?? null }, names.items[l.itemId]?.baseUnitId ?? "", ctx.fractions), counted: l.countedQty,
  }));
  const review = doc.status === "submitted" || doc.status === "posted";
  const exp = new Map((expectation?.lines ?? []).map((e) => [e.lineId, e]));
  // posted: the difference the post made; at review: the one it WILL make (the post's own figures), refreshed on every read
  const diffOf = (l: CountDetail["lines"][number]) => (doc.status === "posted" ? l.diffQty : exp.get(l.id)?.diffQty ?? null);
  // a figure with its unit, kept left-to-right so "-2" never reads "2-" (minor 22)
  const qtyOf = (v: string | null, itemId: string) => (v === null ? "—" : <bdi dir="ltr">{`${fmtNum(v)} ${unit(itemId)}`}</bdi>);
  return (
    <Stack gap="lg">
      <NoPrint>
    <Stack gap="lg">
      <DocumentHeader eyebrow={t("eyebrow")} title={doc.number} status={{ tone: statusTone("count", doc.status), label: t(`status.${doc.status}`) }}
        meta={[
          { term: tc("warehouse"), value: withBranch(warehouseLabel(names, doc.warehouseId, locale), ctx, doc.branchId) },
          { term: t("facts.scope"), value: scope },
          ...(doc.note ? [{ term: tc("docNote"), value: doc.note }] : []),
          ...(doc.cancelReason ? [{ term: t("facts.cancelReason"), value: doc.cancelReason }] : []),
        ]}
        timeline={timeline} timelineLabel={tc("timeline")} links={[{ label: t("title"), href: base(ctx, "counts") }]} />
      <Row><PrintAction label={tp("print")} paper="a4" scope="document" running={printRunning(doc.status, t(`status.${doc.status}`), doc.number)} /></Row>
      <LateSales ctx={ctx} late={late} names={names} locale={locale} />
      {expectation === null ? <Alert tone="warning">{t("reviewFailed")}</Alert> : null}
      <CountSheet companyId={ctx.companyId} fractions={ctx.fractions} lines={sheet} expected={expectation ? Object.fromEntries(expectation.lines.map((e) => [e.lineId, e.diffQty])) : undefined} tills={expectation?.warnings} canCount={ctx.can.count && covers(ctx, doc.branchId)} canPost={ctx.can.countPost && covers(ctx, doc.branchId)} preview={preview}
        count={{ id: doc.id, number: doc.number, status: doc.status, branchId: doc.branchId, warehouseId: doc.warehouseId }} />
      {review ? (
        <Card>
          <Stack>
            <Heading>{tc("lines")}</Heading>
            {doc.status === "submitted" ? <Text variant="meta">{t("previewNote")}</Text> : null}
            {(expectation?.lines ?? []).some((e) => e.afterQty !== "0") ? <Text variant="meta">{t("movedAfterNote")}</Text> : null}
            {doc.status === "submitted" ? <CountCorrections review={expectation} lines={doc.lines} names={names} locale={locale} /> : null}
            <DataTable label={tc("lines")} rows={doc.lines} rowKey={(l) => l.id} rowState={(l) => (diffOf(l) && diffOf(l) !== "0" ? "bad" : undefined)} columns={[
              { key: "item", header: tc("item"), kind: "name", cell: (l) => itemLabel(names, l.itemId, locale) },
              { key: "batch", header: tc("batch"), cell: (l) => (l.batchId ? <bdi>{unbroken(names.batches[l.batchId]?.batchNo ?? "—")}</bdi> : "—") },
              { key: "book", header: t("bookAtStart"), kind: "num", cell: (l) => qtyOf(l.bookQty ?? null, l.itemId) },
              { key: "counted", header: t("counted"), kind: "num", cell: (l) => (l.countedQty === null ? t("notCounted") : qtyOf(l.countedQty, l.itemId)) },
              { key: "after", header: t("movesAfter"), kind: "num", hidden: doc.status !== "posted", cell: (l) => qtyOf(l.movesAfterQty, l.itemId) },
              { key: "diff", header: doc.status === "posted" ? t("diff") : t("diffToPost"), kind: "num", cell: (l) => qtyOf(diffOf(l), l.itemId) },
              // T014: what moved after THIS line was counted stays as it is; a document entered late shows here
              { key: "moved", header: t("movedAfter"), kind: "num", hidden: doc.status !== "submitted", cell: (l) => { const m = exp.get(l.id)?.afterQty; return m === undefined || m === "0" ? "—" : qtyOf(m, l.itemId); } },
              { key: "final", header: t("finalQty"), kind: "num", hidden: doc.status !== "submitted", cell: (l) => qtyOf(exp.get(l.id)?.finalQty ?? null, l.itemId) },
            ]} />
          </Stack>
        </Card>
      ) : null}
    </Stack>
      </NoPrint>
      {/* unified printing: the count on paper; while it is being counted the book stays off it (the counters count blind) and an uncounted
          line is left blank to be filled by hand */}
      <PrintDocument
        {...letterhead}
        title={tp("kind.count")}
        number={doc.number}
        data={{ title: tp("box.count"), rows: [
          { term: t("steps.started"), value: <bdi dir="ltr">{fmtDay(doc.startedAt)}</bdi> },
          ...(doc.postedAt ? [{ term: t("steps.posted"), value: <bdi dir="ltr">{fmtDay(doc.postedAt)}</bdi> }] : []),
          { term: t("facts.scope"), value: scope },
        ] }}
        party={{ title: tp("box.warehouse"), rows: warehouseRows(tc("warehouse"), warehouseLabel(names, doc.warehouseId, locale), ctx, doc.branchId, letterhead.labels.branch) }}
        status={{ label: t(`status.${doc.status}`), tone: printTone(doc.status) }}
        notice={doc.status === "cancelled" ? `${t("status.cancelled")}${doc.cancelReason ? ` — ${t("facts.cancelReason")}: ${doc.cancelReason}` : ""}` : null}
        notes={doc.note ? [{ label: tc("docNote"), value: <bdi>{doc.note}</bdi> }] : []}
        trail={printTrail(timeline, names, ctx, who)}
        signatures={[tp("sign.counter"), tp("sign.storekeeper"), tp("sign.approvedBy")]}
        footer={letterhead.footer}
      >
        {(close) => (
          <PrintTable close={close} label={tc("lines")} rows={doc.lines} rowKey={(l) => l.id} numbered columns={[
            { key: "item", header: tc("item"), cell: (l) => printItem(names, l.itemId, locale) },
            { key: "batch", header: tc("batch"), hidden: doc.lines.every((l) => !l.batchId), cell: (l) => printBatch(names, l.batchId) },
            { key: "unit", header: tc("unit"), cell: (l) => <bdi>{unit(l.itemId)}</bdi> },
            { key: "book", header: t("bookAtStart"), num: true, hidden: !review, cell: (l) => (l.bookQty == null ? "—" : <bdi dir="ltr">{fmtNum(l.bookQty)}</bdi>) },
            { key: "counted", header: t("counted"), num: true, cell: (l) => (l.countedQty !== null ? <bdi dir="ltr">{fmtNum(l.countedQty)}</bdi> : review ? t("notCounted") : "") },
            { key: "after", header: t("movesAfter"), num: true, hidden: doc.status !== "posted", cell: (l) => (l.movesAfterQty === null ? "—" : <bdi dir="ltr">{fmtNum(l.movesAfterQty)}</bdi>) },
            { key: "diff", header: doc.status === "posted" ? t("diff") : t("diffToPost"), num: true, hidden: !review, cell: (l) => { const d = diffOf(l); return d === null ? "—" : <bdi dir="ltr">{fmtNum(d)}</bdi>; } },
          ]} />
        )}
      </PrintDocument>
    </Stack>
  );
}

