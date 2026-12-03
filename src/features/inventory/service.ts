import "server-only";
import { fail, ok } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { scaleLabelRejected } from "@/lib/inventory/ean13";
import { subtreeIds } from "@/lib/inventory/category-tree";
import type { Json } from "@/types/database";
import type { Currency, ItemCursor, ItemDetail, ItemFilters, ItemKind, ItemsPage, LookupItem, LookupResult, PriceListRow } from "@/types/inventory";
import { inventoryRepo, stockRepo } from "./repository";
import type { InventoryRepo, StockRepo } from "./repository";
import type { DocNames } from "@/types/stock";
import type {
  BarcodeInput, BranchPriceInput, BulkPriceInput, CategoryInput, ImportApplyInput, ImportValidateInput, ItemInput, PriceListInput, UnitInput,
} from "./schemas";
import type {
  AdjustmentCancelInput, AdjustmentPostInput, AdjustmentReverseInput, AdjustmentSaveInput, ApprovalRequestInput, CountCancelInput, CountIdInput,
  CountRecordInput, CountStartInput, OpeningApplyInput, OpeningUndoInput, OpeningValidateInput, TransferCancelInput, TransferIdInput,
  TransferReceiveInput, TransferSaveInput,
} from "./schemas";

type Res = Promise<ActionResult<Json>>;

export const ITEMS_PAGE_SIZE = 50;

/** Drops undefined keys (the RPCs read a present key as "change this field"; an absent one keeps it). */
function compact(o: Record<string, Json | undefined>): Record<string, Json> {
  return Object.fromEntries(Object.entries(o).filter(([, v]) => v !== undefined)) as Record<string, Json>;
}
/** Decimal strings from the forms become JSON numbers for the RPCs (they validate scale and range themselves). */
const n = (v: string | null | undefined): number | null | undefined => (v === undefined || v === null ? v : Number(v));

/** The RPC's snake_case lookup items as view models. */
function mapLookupItem(r: Record<string, unknown>): LookupItem {
  const units = Array.isArray(r.units) ? (r.units as Record<string, unknown>[]) : [];
  return {
    id: String(r.id), code: String(r.code), nameAr: String(r.name_ar), nameEn: (r.name_en as string | null) ?? null, kind: r.kind as ItemKind,
    priceCurrency: r.price_currency as Currency, isWeighed: r.is_weighed === true, scaleCode: (r.scale_code as string | null) ?? null,
    match: r.match as LookupItem["match"], matchedItemUnitId: (r.matched_item_unit_id as string | null) ?? null,
    units: units.map((u) => {
      const p = u.price as { amount: string | number | null; native: string | number; currency: Currency; source: "branch" | "list" } | null;
      return {
        itemUnitId: String(u.item_unit_id), unitId: String(u.unit_id), nameAr: String(u.name_ar), factor: String(u.factor),
        barcodes: Array.isArray(u.barcodes) ? (u.barcodes as string[]) : [],
        price: p ? { amount: p.amount === null ? null : String(p.amount), native: String(p.native), currency: p.currency, source: p.source } : null,
      };
    }),
  };
}

/**
 * Inventory service: input shaping (form fields -> RPC payloads) and read shaping. No inventory rule lives here: uniqueness,
 * units, price currency rules, scale parsing and permissions are decided by the RPCs and RLS. The one thing this layer makes sure
 * of is that cost is never READ for a member who may not see it (the caller passes `costVisible`).
 */
export function makeInventoryService(repo: InventoryRepo) {
  async function lookup(companyId: string, query: string, opts: { branchId?: string; listId?: string }): Promise<ActionResult<LookupResult>> {
    const q = query.trim();
    const branch = opts.branchId ?? (await repo.firstBranchId(companyId));
    if (!branch) return fail("BRANCH_OUT_OF_SCOPE");
    const first = await repo.itemLookup(companyId, q, branch, opts.listId);
    if (!first.ok) return first;
    const raw = first.data as { items?: Record<string, unknown>[] } | null;
    const items = (raw?.items ?? []).map(mapLookupItem);
    const result: LookupResult = { items, warnings: first.warnings };

    if (/^[0-9]{13}$/.test(q) && !items.some((i) => i.match === "barcode")) {
      const parsed = await repo.scaleBarcodeParse(companyId, q);
      const label = parsed.ok ? (parsed.data as { scaleCode: string; kind: "weight" | "price"; value: string } | null) : null;
      if (label) {
        const hit = await repo.itemByScaleCode(companyId, label.scaleCode);
        const found = hit ? await repo.itemLookup(companyId, hit.code, branch, opts.listId) : null;
        if (found && !found.ok) return found;
        const list = found?.ok ? ((found.data as { items?: Record<string, unknown>[] } | null)?.items ?? []).map(mapLookupItem) : [];
        return ok({ items: list.filter((i) => i.id === hit?.id), scale: label, warnings: found?.ok ? found.warnings : [] });
      }
      // a label-shaped code that no scale configuration reads: a wrong check digit is refused, never read as an item
      if (items.length === 0 && scaleLabelRejected(q)) result.scaleRejected = true;
    }
    return ok(result, first.warnings);
  }

  return {
    currentUserId: () => repo.currentUserId(),

    // ---------------------------------------------------------------- reads
    listCategories: (companyId: string) => repo.listCategories(companyId),
    listUnits: (companyId: string) => repo.listUnits(companyId),
    listPriceLists: (companyId: string) => repo.listPriceLists(companyId),
    listTaxes: (companyId: string) => repo.listTaxes(companyId),
    firstBranchId: (companyId: string) => repo.firstBranchId(companyId),

    async itemsPage(
      companyId: string,
      filters: ItemFilters,
      after: ItemCursor | null,
      opts: { costVisible: boolean; defaultListId?: string | null },
    ): Promise<ItemsPage> {
      const categoryIds = filters.categoryId ? subtreeIds(await repo.listCategories(companyId), filters.categoryId) : undefined;
      const { rows, next } = await repo.listItems(companyId, { filters, categoryIds, after, limit: ITEMS_PAGE_SIZE, defaultListId: opts.defaultListId });
      if (!opts.costVisible) return { rows, next, costVisible: false };
      const costs = await repo.itemCosts(companyId, rows.map((r) => r.id));
      return { rows: rows.map((r) => ({ ...r, cost: costs.get(r.id) ?? null })), next, costVisible: true };
    },

    getItem: (companyId: string, id: string, opts: { costVisible: boolean }): Promise<ItemDetail | null> =>
      repo.getItem(companyId, id, opts.costVisible),

    lookup,

    /**
     * The pound price the server computes for each unit of a dollar-priced item, per active list (item_lookup: the rate, the rounding
     * step and a branch price all apply there). Nothing is computed here. Empty for a pound-priced item.
     */
    async sdgPrices(companyId: string, item: Pick<ItemDetail, "id" | "code" | "priceCurrency">, lists: PriceListRow[], branchId?: string) {
      const prices: Record<string, { amount: string | null; source: "branch" | "list" }> = {};
      const warnings: { code: string; detail?: unknown }[] = [];
      if (item.priceCurrency !== "USD") return { prices, warnings };
      const branch = branchId ?? (await repo.firstBranchId(companyId));
      if (!branch) return { prices, warnings };
      for (const list of lists.filter((l) => l.isActive)) {
        const res = await repo.itemLookup(companyId, item.code, branch, list.id);
        if (!res.ok) continue;
        const mine = ((res.data as { items?: Record<string, unknown>[] } | null)?.items ?? []).map(mapLookupItem).find((i) => i.id === item.id);
        for (const u of mine?.units ?? []) if (u.price) prices[`${list.id}|${u.itemUnitId}`] = { amount: u.price.amount, source: u.price.source };
        for (const w of res.warnings) if (!warnings.some((x) => x.code === w.code)) warnings.push(w);
      }
      return { prices, warnings };
    },

    async priceScopeCount(companyId: string, priceListId: string, categoryId: string | undefined): Promise<number> {
      const ids = categoryId ? subtreeIds(await repo.listCategories(companyId), categoryId) : null;
      return repo.countPricesInScope(companyId, priceListId, ids);
    },

    // ---------------------------------------------------------------- writes
    saveItem: (i: ItemInput): Res =>
      repo.itemUpsert(i.companyId, compact({
        id: i.id,
        code: i.code,
        name_ar: i.nameAr,
        name_en: i.nameEn,
        category_id: i.categoryId,
        kind: i.kind,
        base_unit_id: i.baseUnitId,
        price_currency: i.priceCurrency,
        tax_id: i.taxId,
        track_batches: i.trackBatches,
        is_weighed: i.isWeighed,
        scale_code: i.scaleCode,
        expiry_alert_days: i.expiryAlertDays,
        min_stock: n(i.minStock),
        is_active: i.isActive,
        units: i.units.map((u) => ({ unit_id: u.unitId, factor: Number(u.factor), barcodes: u.barcodes })),
        prices: i.prices?.map((p) => ({ price_list_id: p.priceListId, unit_id: p.unitId, price: Number(p.price) })),
      })),

    generateBarcode: (i: BarcodeInput): Res => repo.barcodeGenerate(i.companyId, i.itemUnitId),

    saveCategory: (i: CategoryInput): Res =>
      repo.itemCategoryUpsert(i.companyId, compact({ id: i.id, name_ar: i.nameAr, name_en: i.nameEn, parent_id: i.parentId, is_active: i.isActive })),
    saveUnit: (i: UnitInput): Res => repo.unitUpsert(i.companyId, compact({ id: i.id, name_ar: i.nameAr, name_en: i.nameEn, is_active: i.isActive })),
    savePriceList: (i: PriceListInput): Res =>
      repo.priceListUpsert(i.companyId, compact({ id: i.id, name_ar: i.nameAr, name_en: i.nameEn, is_default: i.isDefault, is_active: i.isActive })),

    setBranchPrice: (i: BranchPriceInput): Res =>
      repo.branchPriceSet(i.companyId, i.branchId, i.priceListId, i.itemUnitId, i.price === null ? null : Number(i.price)),

    bulkPrice: (i: BulkPriceInput): Res =>
      repo.itemPricesBulkUpdate(i.companyId, compact({ price_list_id: i.priceListId, category_id: i.categoryId }), Number(i.percent)),

    validateImport: (i: ImportValidateInput): Res => repo.importItemsValidate(i.companyId, i.rows),
    applyImport: (i: ImportApplyInput): Res =>
      repo.importItemsApply(i.companyId, compact({ rows: i.rows, request_id: i.requestId, file_name: i.fileName })),
  };
}

export const inventoryService = makeInventoryService(inventoryRepo);
export type InventoryService = typeof inventoryService;

// ====================================================================== stock documents (T003 Task 9b)
// Payload shaping (form fields -> the RPCs' keys) and the reads the document screens render. No stock rule lives here: scope, stock,
// versions, approvals and permissions are the RPCs'. Two answers are interpreted, both as TRD 03 tells the client to:
//   - send / cancel of a transfer have no request id; DOCUMENT_NOT_DRAFT {status} with the status the call wanted means the first
//     attempt went through (§5.4 m-6), so it is reported as done;
//   - a write-off post with a token refused as INVALID_APPROVER is told apart from "the draft changed" by reading the version again
//     (the RPC binds the token to post-v<current>; a token for the version shown cannot match a newer one, §5.6).

const PERMISSION_OF: Record<ApprovalRequestInput["context"]["type"], string> = { stock_write_off: "inventory.adjust", stock_transfer: "inventory.adjust" };

export function makeStockService(repo: StockRepo, inv: InventoryRepo) {
  /** Names of everything a document's lines point at, read once per page. */
  async function names(companyId: string, refs: { itemIds: string[]; batchIds: string[] }): Promise<DocNames> {
    const uniq = (a: string[]) => [...new Set(a.filter(Boolean))];
    const [items, units, batches, warehouses, people] = await Promise.all([
      repo.itemRefs(companyId, uniq(refs.itemIds)), inv.listUnits(companyId), repo.batchRefs(companyId, uniq(refs.batchIds)),
      repo.warehouses(companyId, true), repo.people(companyId),
    ]);
    return {
      items: Object.fromEntries(items.map((i) => [i.id, i])),
      units: Object.fromEntries(units.map((u) => [u.id, { id: u.id, nameAr: u.nameAr, nameEn: u.nameEn }])),
      batches: Object.fromEntries(batches.map((b) => [b.id, { batchNo: b.batchNo, expiryDate: b.expiryDate }])),
      warehouses: Object.fromEntries(warehouses.map((w) => [w.id, w])),
      people: Object.fromEntries(people.flatMap((p) => [[p.userId, p], [p.memberId, p]])),
    };
  }

  return {
    me: (companyId: string) => repo.me(companyId),
    names,
    warehouses: (companyId: string) => repo.warehouses(companyId),
    approvers: async (companyId: string, branchId: string, exceptUserId?: string) => {
      const people = await repo.people(companyId);
      const mine = new Set(people.filter((p) => p.userId === exceptUserId).map((p) => p.memberId));
      return (await repo.approvers(companyId, branchId, "inventory.adjust")).filter((a) => !mine.has(a.memberId));
    },
    itemStock: (companyId: string, itemId: string, warehouseId: string) => repo.itemStock(companyId, itemId, warehouseId),

    transfers: repo.transfers, transfer: repo.transfer,
    counts: repo.counts, count: repo.count,
    adjustments: repo.adjustments, adjustment: repo.adjustment,
    openings: repo.openings, opening: repo.opening,

    // ---------------------------------------------------------------- transfers
    saveTransfer: (i: TransferSaveInput): Res =>
      repo.transferSaveDraft(i.companyId, compact({
        id: i.id, request_id: i.id ? undefined : i.requestId, source_warehouse_id: i.sourceWarehouseId, dest_warehouse_id: i.destWarehouseId,
        note: i.note ?? (i.id ? null : undefined), staged: i.staged,
        lines: i.lines.map((l) => compact({ item_id: l.itemId, unit_id: l.unitId, qty: l.qty, batch_id: l.batchId, note: l.note })),
      })),

    async sendTransfer(i: TransferIdInput): Res {
      const res = await repo.transferSend(i.companyId, i.transferId);
      const st = !res.ok ? (res.detail as { status?: string } | undefined)?.status : undefined;
      if (!res.ok && res.code === "DOCUMENT_NOT_DRAFT" && (st === "sent" || st === "received")) return ok({ id: i.transferId, status: st, alreadyDone: true });
      return res;
    },

    receiveTransfer: (i: TransferReceiveInput): Res =>
      repo.transferReceive(i.companyId, i.transferId, {
        request_id: i.requestId,
        lines: i.lines.map((l) => compact({ line_id: l.lineId, qty_received: l.qtyReceived, note: l.note })),
      }, i.approvalToken ? { token: i.approvalToken } : null),

    async cancelTransfer(i: TransferCancelInput): Res {
      const res = await repo.transferCancel(i.companyId, i.transferId, i.reason ?? null);
      if (!res.ok && res.code === "DOCUMENT_NOT_DRAFT" && (res.detail as { status?: string } | undefined)?.status === "cancelled") {
        return ok({ id: i.transferId, status: "cancelled", alreadyDone: true });
      }
      return res;
    },

    // ---------------------------------------------------------------- counts
    startCount: (i: CountStartInput): Res =>
      repo.countStart(i.companyId, i.warehouseId, compact({ request_id: i.requestId, note: i.note, category_id: i.categoryId, item_ids: i.itemIds })),
    recordCount: (i: CountRecordInput): Res =>
      repo.countRecord(i.companyId, i.countId, {
        request_id: i.requestId, lines: i.lines.map((l) => compact({ item_id: l.itemId, batch_id: l.batchId, counted_qty: l.countedQty })),
      }),
    submitCount: (i: CountIdInput): Res => repo.countSubmit(i.companyId, i.countId),
    postCount: (i: CountIdInput): Res => repo.countPost(i.companyId, i.countId),
    cancelCount: (i: CountCancelInput): Res => repo.countCancel(i.companyId, i.countId, i.reason ?? null),

    // ---------------------------------------------------------------- write-offs
    saveAdjustment: (i: AdjustmentSaveInput): Res =>
      repo.adjustmentSaveDraft(i.companyId, compact({
        id: i.id, request_id: i.id ? undefined : i.requestId, warehouse_id: i.warehouseId, reason: i.reason, note: i.note ?? (i.id ? null : undefined),
        lines: i.lines.map((l) => compact({ item_id: l.itemId, unit_id: l.unitId, qty: l.qty, batch_id: l.batchId, reason: l.reason, note: l.note })),
      })),
    cancelAdjustment: (i: AdjustmentCancelInput): Res => repo.adjustmentCancel(i.companyId, i.adjustmentId, i.reason ?? null),

    async postAdjustment(i: AdjustmentPostInput): Res {
      // own session (an approver who is not a maker, or the owner): {version}; else the approver's token, bound to post-v<version>
      const res = await repo.adjustmentPost(i.companyId, i.adjustmentId, i.approvalToken ? { token: i.approvalToken } : { version: i.version }, i.requestId);
      if (!res.ok && res.code === "INVALID_APPROVER" && i.approvalToken && !(res.detail as { reason?: string } | undefined)?.reason) {
        const now = await repo.adjustmentVersion(i.companyId, i.adjustmentId);
        if (now !== null && now !== i.version) return fail("VALIDATION_FAILED", { errors: [{ field: "version", code: "stale" }] });
      }
      return res;
    },

    reverseAdjustment: (i: AdjustmentReverseInput): Res =>
      repo.adjustmentReverse(i.companyId, i.adjustmentId, i.reason, i.approvalToken ? { token: i.approvalToken } : null, i.requestId),

    /** A one-off token for the approver's PIN, bound to the document. A wrong or locked PIN comes back as INVALID_APPROVER. */
    async requestApproval(i: ApprovalRequestInput): Promise<ActionResult<{ token: string; expiresAt: string }>> {
      const res = await repo.approvalRequestV2(i.companyId, i.approverMemberId, i.pin, PERMISSION_OF[i.context.type], i.context);
      if (!res.ok) return res;
      const d = res.data as { ok?: boolean; approval_token?: string; expires_at?: string; locked_until?: string } | null;
      if (!d?.ok || !d.approval_token) return fail("INVALID_APPROVER", d?.locked_until ? { locked_until: d.locked_until } : undefined);
      return ok({ token: d.approval_token, expiresAt: d.expires_at ?? "" });
    },

    // ---------------------------------------------------------------- opening stock
    validateOpening: (i: OpeningValidateInput): Res => repo.openingStockValidate(i.companyId, openingRows(i.rows)),
    applyOpening: (i: OpeningApplyInput): Res => repo.openingStockApply(i.companyId, { request_id: i.requestId, rows: openingRows(i.rows) }),
    undoOpening: (i: OpeningUndoInput): Res => repo.openingStockUndo(i.companyId, i.openingId, i.reason),
  };
}

/** Empty optional cells are left out (the RPC reads a present key as given). */
function openingRows(rows: OpeningValidateInput["rows"]): Json {
  return rows.map((r) => compact({
    warehouse_code: r.warehouse_code, item_code: r.item_code, unit: r.unit, qty: r.qty, unit_cost: r.unit_cost,
    batch_no: r.batch_no || undefined, expiry_date: r.expiry_date || undefined,
  }));
}

export const stockService = makeStockService(stockRepo, inventoryRepo);
export type StockService = typeof stockService;
