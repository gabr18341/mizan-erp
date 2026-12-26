import { getTranslations } from "next-intl/server";
import { cookies } from "next/headers";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { CountDocView, CountListView, CountNewView } from "@/features/inventory/components/stock/views-counts";
import { toEditorLines } from "@/features/inventory/components/stock/views-common";
import { OpeningListView, OpeningRestrictedView } from "@/features/inventory/components/stock/views-opening";
import { OpeningDocView } from "@/features/inventory/components/stock/views-opening-doc";
import { TransferListView } from "@/features/inventory/components/stock/views-transfers";
import { TransferNewView } from "@/features/inventory/components/stock/views-transfer-new";
import { TransferDocView } from "@/features/inventory/components/stock/views-transfer-doc";
import { WriteOffListView } from "@/features/inventory/components/stock/views-writeoffs";
import { WriteOffNewView } from "@/features/inventory/components/stock/views-writeoff-new";
import { WriteOffDocView } from "@/features/inventory/components/stock/views-writeoff-doc";
import type { ShellData } from "@/types/platform";
import { fieldMessage } from "@/lib/actions/error-message";
import { todayIso } from "@/lib/date/dates";
import { COUNT_REFUSAL, PAST_DAY, voucherScreens } from "../../../voucher-screens";
import { currentBranchId } from "@/lib/branch/current-branch";
import { sampleRate } from "../../../accounting-sample";
import { sampleCategories } from "../../../inventory-sample";
import { sampleShell } from "../../../sample";
import { PreviewRefresh } from "../../../PreviewRefresh";
import { letterheadFrom } from "@/components/print-letterhead";
import { sampleCompany, sampleLogo } from "../../../print-sample";
import {
  ownerCtx, sampleAdjustments, sampleApprovers, sampleCountOpen, sampleCountPosted, sampleCounts, sampleCountSubmitted, sampleNames, sampleOpening, sampleOpenings,
  sampleReversal, sampleTransferDraft, sampleTransferReceived, sampleTransfers, sampleTransferSent, sampleWarehouses, sampleWriteOffDraft, sampleWriteOffPosted,
  sampleWriteOffReversed, storeCtx, storeWarehouses, W, sampleCountCorrected, sampleCountExpectation, sampleLateCounts, sampleTills, sampleTransferDraftChanged, sampleWriteOffDraftChanged,
  sampleFractions, sampleDestinations, PREVIEW_TZ,
} from "../../../stock-sample";
import { branchScope } from "@/lib/branch/list-scope";

/** Stock document previews with sample data (T003 9b), one per screen and state; see SCREENS for the names. */
export default function StockPreview({ params, searchParams }: PageProps<"/design/inventory/stock/[screen]">) {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <Body params={params} searchParams={searchParams} />
      </DesignGate>
    </Suspense>
  );
}

const storeShell: ShellData = {
  ...sampleShell, role: "storekeeper", allBranches: false, branches: sampleShell.branches.filter((b) => storeCtx.accessible !== "all" && storeCtx.accessible.has(b.id)),
  can: { ...sampleShell.can, costView: false, stockAdjust: false, stockCountPost: false, stockOpening: false, accounts: false, journal: false, reports: false, periods: false, opening: false, settings: false, members: false },
};

async function Body({ params, searchParams }: { params: Promise<{ screen: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ screen }, sp, jar] = await Promise.all([params, searchParams, cookies()]);
  // a change saved elsewhere, as the next read sees it (the preview e2e sets this cookie after the page loaded)
  const changed = jar.get("mz-preview-changed")?.value === "1";
  // ?stallMs=: the editors' re-read stall time, shorter than the shared 60 s, so the preview e2e can see it (M4-2)
  const stallMs = typeof sp.stallMs === "string" && /^\d{3,5}$/.test(sp.stallMs) ? Number(sp.stallMs) : undefined;
  const cost = await getTranslations("inventoryCost.opening");
  const costLabels = { unitCost: cost("unitCost"), value: cost("value") };
  // ?dated=1: a document with a past date (O32); ?error=date: the database's «future date» sentence on the date field
  const dated = sp.dated === "1";
  const te = await getTranslations("errors");
  const dateErrors = { form: null, fields: { doc_date: fieldMessage(te, "doc_date", "future") }, lines: {}, rows: {} };
  const closed = { ok: false as const, code: "PERIOD_CLOSED" as const, detail: { date: PAST_DAY } };
  const countRefusal = { ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors: [COUNT_REFUSAL] } };
  // the count was posted today (the only day left is today) / the refusal comes from the destination warehouse of an auto-received send
  const countToday = { ...countRefusal, detail: { errors: [{ ...COUNT_REFUSAL, count_date: todayIso(PREVIEW_TZ) }] } };
  const countDest = { ...countRefusal, detail: { errors: [{ ...COUNT_REFUSAL, warehouse_id: sampleTransferDraft.destWarehouseId }] } };
  const beforeSend = { ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors: [{ field: "doc_date", code: "before_send" }] } };
  const linesOf = (d: typeof sampleTransferDraft) => toEditorLines(d.lines, sampleNames, "ar", sampleFractions);
  const as = sp.as === "store" ? "store" : "owner";
  const shell = as === "store" ? storeShell : sampleShell;
  // the current branch of the preview comes from ?branch= like a real page (R42)
  const base = as === "store" ? storeCtx : ownerCtx;
  // ?post=off: the owner switched inventory.voucher.post off for this member's role (effective permission), so no post button
  // the company day of this render, computed here on the server like the real pages do (stockCtx)
  const ctx = { ...base, scope: branchScope(shell, sp, `/design/inventory/stock/${screen}`, ["warehouse"]), timezone: PREVIEW_TZ, today: todayIso(PREVIEW_TZ), branch: currentBranchId(sp, shell.branches) ?? base.branch, documentBranch: currentBranchId(sp, shell.branches) ?? base.documentBranch, can: sp.post === "off" ? { ...base.can, voucherPost: false } : base.can };
  const here = (r: { branchId: string }) => !ctx.scope || r.branchId === ctx.scope.branchId;
  const letterhead = await letterheadFrom(sampleCompany, sampleLogo);
  const SCREENS: Record<string, () => Promise<React.ReactNode> | React.ReactNode> = {
    // ?many=1: a full first page (the cap), to show the «latest 100 only» note
    transfers: () => TransferListView({ ctx, rows: sp.many === "1" ? Array.from({ length: 100 }, (_, i) => ({ ...sampleTransfers[i % sampleTransfers.length], id: `many-${i}`, number: `TRF-MAIN-${200 - i}` })) : sampleTransfers.filter((r) => !ctx.scope || [r.sourceBranchId, r.destBranchId].includes(ctx.scope.branchId)), names: sampleNames, tab: "all" }),
    "transfer-new": () => TransferNewView({
      ctx, warehouses: as === "store" ? storeWarehouses : sampleWarehouses, destinations: as === "store" ? sampleDestinations : sampleWarehouses, defaultWarehouseId: as === "store" ? W.kh : W.main,
      initial: sp.error || dated ? { sourceWarehouseId: W.main, destWarehouseId: W.kh, staged: false, note: "", docDate: dated ? PAST_DAY : ctx.today, lines: linesOf(sampleTransferSent).map((l, i) => (i === 1 ? { ...l, qty: "40,5" } : i === 2 ? { ...l, qty: "60", batchId: "", trackBatches: true } : l)) } : undefined,
      preview: sp.error === "date" ? { errors: dateErrors } : sp.error ? { problems: { [sampleTransferSent.lines[1].id]: "comma", [sampleTransferSent.lines[2].id]: "batch" } } : undefined,
    }),
    "transfer-draft": () => TransferDocView({ letterhead, ctx, doc: { ...(changed ? sampleTransferDraftChanged : sampleTransferDraft), docDate: dated ? PAST_DAY : null }, names: sampleNames, warehouses: sampleWarehouses, destinations: sampleWarehouses, approvers: [],
      // ?saveOk=1: the editor's save answers «saved» (3 s later) instead of calling the server; the cookie decides what the re-read holds
      preview: { actions: sp.sendStale === "1" ? { sendStale: true } : sp.sendFail === "period" ? { fail: { send: closed } } : sp.sendFail === "count" ? { fail: { send: countRefusal } } : sp.sendFail === "countDest" ? { fail: { send: countDest } } : sp.sendFail === "countToday" ? { fail: { send: countToday } } : undefined,
        editor: sp.saveOk === "1" ? { saveAs: sampleTransferDraft.number, stallMs } : sp.error === "date" ? { errors: dateErrors } : undefined } }),
    "transfer-receive": () => TransferDocView({
      letterhead, ctx: { ...storeCtx, today: ctx.today }, doc: sampleTransferSent, names: sampleNames, warehouses: [], destinations: [], approvers: sampleApprovers.slice(0, 1),
      // ?receiveDate=past: the receipt dated a day before today; ?refused=period|beforeSend: the database's answer to the receipt (O32)
      preview: { actions: { ...(sp.receiveDate === "past" ? { receiveDate: "2026-12-02" } : {}), ...(sp.refused === "period" ? { fail: { receive: closed } } : sp.refused === "count" ? { fail: { receive: countRefusal } } : sp.refused === "countToday" ? { fail: { receive: countToday } } : sp.refused === "beforeSend" ? { fail: { receive: beforeSend } } : {}), ...(sp.short ? { entries: { [sampleTransferSent.lines[0].id]: { text: "10", note: "" }, [sampleTransferSent.lines[1].id]: { text: "38", note: "كيسان ممزقان" }, [sampleTransferSent.lines[2].id]: { text: "", note: "" } }, tried: true, approval: sp.short === "approval" } : {}) } },
    }),
    "transfer-received": () => TransferDocView({ letterhead, ctx, doc: sampleTransferReceived, names: sampleNames, warehouses: [], destinations: [], approvers: [] }),
    counts: () => CountListView({ ctx, rows: sampleCounts.filter(here), names: sampleNames, categories: sampleCategories, tab: "open", late: sp.late === "1" ? sampleLateCounts : [] }),
    "count-new": () => CountNewView({ ctx, warehouses: as === "store" ? storeWarehouses : sampleWarehouses, categories: sampleCategories, defaultWarehouseId: as === "store" ? W.kh : W.main,
      // ?correct=1: opened by «صحّح الجرد» (T014)
      chosen: sp.correct === "1" ? sampleLateCounts[0].items.map((i) => ({ id: i.itemId, label: sampleNames.items[i.itemId].nameAr })) : undefined,
      preview: sp.error ? { scope: "category", errors: { form: null, fields: { scope: "في النطاق صنف على جرد آخر مفتوح في هذا المخزن — اعتمد ذلك الجرد أو ألغِه، أو غيّر النطاق" }, lines: {}, rows: {} } } : undefined }),
    "count-sheet": () => CountDocView({ letterhead, ctx: storeCtx, doc: sampleCountOpen, names: sampleNames, categories: sampleCategories,
      preview: sp.error ? { entries: { [`${sampleCountOpen.lines[4].itemId}:`]: "7,25" }, problems: true } : { entries: { [`${sampleCountOpen.lines[4].itemId}:`]: "7.250" }, slowSave: sp.slowSave === "1" } }),
    "count-review": () => CountDocView({ letterhead, ctx, doc: sampleCountSubmitted, names: sampleNames, categories: sampleCategories, // ?tills=1: what to check before the post; ?corrected=1: a cancellation after the counting; ?review=failed: the figures could not be read
      expectation: sp.review === "failed" ? null : { ...(sp.corrected === "1" ? sampleCountCorrected : sampleCountExpectation), warnings: sp.tills === "1" ? sampleTills : [] } }),
    "count-posted": () => CountDocView({ letterhead, ctx, doc: sampleCountPosted, names: sampleNames, categories: sampleCategories, late: sp.late === "1" ? sampleLateCounts : [] }),
    "write-offs": () => WriteOffListView({ ctx, rows: sampleAdjustments.filter(here), names: sampleNames, tab: "all" }),
    "write-off-new": () => WriteOffNewView({ ctx, warehouses: sampleWarehouses, defaultWarehouseId: W.main,
      initial: { warehouseId: W.main, reason: "expired", note: "", docDate: dated ? PAST_DAY : ctx.today, lines: toEditorLines(sampleWriteOffDraft.lines, sampleNames, "ar", sampleFractions, "expired") },
      preview: sp.error === "date" ? { errors: dateErrors } : undefined }),
    "write-off-draft": () => WriteOffDocView({ letterhead, ctx: as === "store" ? { ...storeCtx, today: ctx.today, branch: null, accessible: new Set([sampleWriteOffDraft.branchId]) } : ctx, doc: { ...(changed ? sampleWriteOffDraftChanged : sampleWriteOffDraft), docDate: dated ? PAST_DAY : null }, names: sampleNames, warehouses: sampleWarehouses, approvers: sampleApprovers,
      preview: { approval: sp.approval === "1" ? "post" : undefined, stale: sp.stale === "1", failPost: sp.postFail === "count" ? countRefusal : sp.postFail === "period" ? closed : undefined }, editorPreview: sp.saveOk === "1" ? { saveAs: sampleWriteOffDraft.number, stallMs } : sp.error === "date" ? { errors: dateErrors } : undefined }),
    "write-off-posted": () => WriteOffDocView({ letterhead, ctx, doc: sampleWriteOffPosted, names: sampleNames, warehouses: [], approvers: sampleApprovers, preview: { replayed: sp.replayed === "1" } }),
    "write-off-reversed": () => WriteOffDocView({ letterhead, ctx, doc: sampleWriteOffReversed, names: sampleNames, warehouses: [], approvers: [] }),
    reversal: () => WriteOffDocView({ letterhead, ctx, doc: sampleReversal, names: sampleNames, warehouses: [], approvers: [] }),
    opening: () => OpeningListView({ ctx, rows: sampleOpenings, warehouses: sampleWarehouses, defaultWarehouseId: W.main, cost: costLabels,
      preview: sp.state === "errors" ? {
        rows: [
          { key: "a", warehouseCode: "MAIN", itemCode: "SUG1", unit: "كرتونة", qty: "10", unitCost: "26500", batchNo: "", expiryDate: "" },
          { key: "b", warehouseCode: "MAIN", itemCode: "MLK1", unit: "حبة", qty: "60", unitCost: "1850", batchNo: "", expiryDate: "" },
          { key: "c", warehouseCode: "KH", itemCode: "RICE5", unit: "حبة", qty: "40", unitCost: "8200", batchNo: "", expiryDate: "" },
        ],
        check: { signature: JSON.stringify([
          { warehouse_code: "MAIN", item_code: "SUG1", unit: "كرتونة", qty: "10", unit_cost: "26500" },
          { warehouse_code: "MAIN", item_code: "MLK1", unit: "حبة", qty: "60", unit_cost: "1850" },
          { warehouse_code: "KH", item_code: "RICE5", unit: "حبة", qty: "40", unit_cost: "8200" },
        ]), valid: false, rows: 3, items: 3, entryDate: "2026-01-01", truncated: false, count: 2,
        errors: { 2: { batch_no: "هذا الصنف يتتبع التشغيلات — اختر التشغيلة" }, 3: { item: "لهذا الصنف مخزون افتتاحي في هذا المخزن من قبل — صحّحه بجرد" } } },
      } : sp.state === "applied" ? { applied: { id: sampleOpening.id, rows: 3, value: "1180500" } } : undefined }),
    "opening-doc": () => OpeningDocView({ letterhead, ctx, doc: sampleOpening, names: sampleNames, preview: { open: sp.undo === "1", error: sp.undo === "1" && sp.refused ? "تحرّك صنف من هذا المستند بعده (بيع أو تحويل أو جرد) — لا يمكن التراجع" : undefined } }),
    "opening-restricted": () => OpeningRestrictedView(),
    "issue-vouchers": voucherScreens(ctx, sp, "issue", "list"),
    "receipt-vouchers": voucherScreens(ctx, sp, "receipt", "list"),
    "issue-voucher-new": voucherScreens(ctx, sp, "issue", "new"),
    "receipt-voucher-new": voucherScreens(ctx, sp, "receipt", "new"),
    "issue-voucher-draft": voucherScreens(ctx, sp, "issue", "draft"),
    "receipt-voucher-draft": voucherScreens(ctx, sp, "receipt", "draft"),
    "issue-voucher-posted": voucherScreens(ctx, sp, "issue", "posted"),
    "receipt-voucher-posted": voucherScreens(ctx, sp, "receipt", "posted"),
  };
  const render = SCREENS[screen];
  if (!render) notFound();
  return (
    <AppShell logos={shellLogos} data={shell} rate={sampleRate}>
      {await render()}
      {sp.refresh === "1" ? <PreviewRefresh /> : null}
    </AppShell>
  );
}
