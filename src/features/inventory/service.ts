import "server-only";
import Decimal from "decimal.js";
import { fail, ok } from "@/lib/actions/result";
import { todayIso } from "@/lib/date/dates";
/** the zone a company falls back to when its stored zone name is not valid */
const DEFAULT_COMPANY_TZ = "Africa/Khartoum";
import { sumDecimal } from "@/lib/money/decimal-sum";
import { parseQuantity } from "@/lib/money/numerals";
import type { ActionResult } from "@/lib/actions/result";
import { nameKept, nameRecorded } from "@/lib/actions/recorded";
import { scaleLabelRejected } from "@/lib/inventory/ean13";
import { subtreeIds } from "@/lib/inventory/category-tree";
import { ITEM_IMAGE_MAX_BYTES, ITEM_THUMB_MAX_BYTES, sniffImage } from "@/lib/inventory/item-image";
import type { Json } from "@/types/database";
import type { Currency, ItemCursor, ItemDetail, ItemFilters, ItemKind, ItemsPage, ItemWarehouseBalance, LookupItem, LookupResult, LookupUse, PriceListRow } from "@/types/inventory";
import { OVERRIDABLE_PERMISSIONS, inventoryRepo, reportRepo, settingsRepo, stockRepo } from "./repository";
import type { InventoryRepo, ReportRepo, SettingsRepo, StockRepo } from "./repository";
import { undeliveredQuery } from "@/lib/inventory/deliveries";
import type { UndeliveredFilterKey } from "@/lib/inventory/deliveries";
import { availableOf } from "@/lib/inventory/available";
import { latinDigits, slipQuery } from "@/lib/inventory/slips";
import type { SlipFilterKey } from "@/lib/inventory/slips";
import { CSV_LIST_LIMIT, CSV_ROWS_CAP, LIST_LIMIT, REPORT_DEFS, SCREEN_LIMIT, rpcFilters, toView } from "@/lib/inventory/reports";
import type { InventoryReport, ReportQuery, ReportView } from "@/lib/inventory/reports";
import { countReviewFromRpc } from "@/lib/inventory/counts";
import type { CountReview, DocNames, WarehouseOption } from "@/types/stock";
import type { VoucherDetail, VoucherDirection, VoucherFilters, VoucherList, VoucherReason } from "@/types/voucher";
import { unreceivedQuery } from "@/lib/inventory/receipts";
import type { UnreceivedFilterKey } from "@/lib/inventory/receipts";
import { readReceiptLoad, readUnreceived, unreceivedRpcFilters } from "./receipt-read";
import type { ReceiptLoad, ReceiptNoteInput, RequestNote, UnreceivedFilters, UnreceivedList } from "@/types/receipt";
import type { PriceSuggestion } from "@/types/purchases";
import { readDeliveryLoad, readUndelivered, undeliveredRpcFilters } from "./delivery-read";
import type { DeliveryLoad, DeliveryNoteInput, UndeliveredFilters, UndeliveredList } from "@/types/delivery";
import { readSlips, slipRpcFilters } from "./slip-read";
import type { SlipFilters, SlipKey, SlipList, SlipRow } from "@/types/slip";
import { readVoucherDetail, readVoucherList, readVoucherReasons } from "./voucher-read";
import type {
  BarcodeInput, BranchPriceInput, BulkPriceInput, CategoryInput, ImportApplyInput, ImportValidateInput, ItemImageInput, ItemInput, PriceListInput, UnitInput,
} from "./schemas";
import type {
  AdjustmentCancelInput, AdjustmentPostInput, AdjustmentReverseInput, AdjustmentSaveInput, ApprovalRequestInput, CountCancelInput, CountIdInput,
  CountRecordInput, CountStartInput, OpeningApplyInput, OpeningUndoInput, OpeningValidateInput, TransferCancelInput, TransferSendInput,
  TransferReceiveInput, TransferSaveInput, VoucherCancelInput, VoucherPostInput, VoucherReasonInput, VoucherSaveInput,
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
    priceCurrency: r.price_currency as Currency, taxId: (r.tax_id as string | null | undefined) ?? null, isWeighed: r.is_weighed === true, scaleCode: (r.scale_code as string | null) ?? null,
    match: r.match as LookupItem["match"], matchedItemUnitId: (r.matched_item_unit_id as string | null) ?? null,
    saleUnitId: (r.sale_unit_id as string | null | undefined) ?? null, purchaseUnitId: (r.purchase_unit_id as string | null | undefined) ?? null,
    isSellable: r.is_sellable !== false, isPurchasable: r.is_purchasable !== false, description: (r.description as string | null | undefined) ?? null,
    brand: (r.brand as string | null | undefined) ?? null, thumbPath: (r.thumb_path as string | null | undefined) ?? null,
    units: units.map((u) => {
      const p = u.price as { amount: string | number | null; native: string | number; currency: Currency; source: "branch" | "list" } | null;
      const m = u.min_price as { amount: string | number | null; native: string | number; currency: Currency } | null | undefined;
      return {
        itemUnitId: String(u.item_unit_id), unitId: String(u.unit_id), nameAr: String(u.name_ar), factor: String(u.factor),
        barcodes: Array.isArray(u.barcodes) ? (u.barcodes as string[]) : [],
        price: p ? { amount: p.amount === null ? null : String(p.amount), native: String(p.native), currency: p.currency, source: p.source } : null,
        minPrice: m ? { amount: m.amount === null ? null : String(m.amount), native: String(m.native), currency: m.currency } : null,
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
  /**
   * T009: the RPC answers the first 20 matches of all, of what is for sale and of what is bought; `use` keeps the 20 the screen may offer. An item found by
   * its exact code or barcode and left out is named, so the search says why it is not there.
   */
  function offered(items: LookupItem[], use: LookupUse | undefined): Pick<LookupResult, "items" | "notOffered"> {
    const may = (i: LookupItem) => (use === "sale" ? i.isSellable !== false : use === "purchase" ? i.isPurchasable !== false : true);
    const out = items.find((i) => i.match !== "name" && !may(i));
    return { items: items.filter(may).slice(0, 20), ...(out ? { notOffered: { code: out.code, nameAr: out.nameAr, nameEn: out.nameEn } } : {}) };
  }

  async function lookup(companyId: string, query: string, opts: { branchId?: string; listId?: string; use?: LookupUse }): Promise<ActionResult<LookupResult>> {
    const q = query.trim();
    const branch = opts.branchId ?? (await repo.firstBranchId(companyId));
    if (!branch) return fail("BRANCH_OUT_OF_SCOPE");
    const first = await repo.itemLookup(companyId, q, branch, opts.listId);
    if (!first.ok) return first;
    const raw = first.data as { items?: Record<string, unknown>[] } | null;
    const items = (raw?.items ?? []).map(mapLookupItem);
    const result: LookupResult = { ...offered(items, opts.use), warnings: first.warnings };

    if (/^[0-9]{13}$/.test(q) && !items.some((i) => i.match === "barcode")) {
      const parsed = await repo.scaleBarcodeParse(companyId, q);
      const label = parsed.ok ? (parsed.data as { scaleCode: string; kind: "weight" | "price"; value: string } | null) : null;
      if (label) {
        const hit = await repo.itemByScaleCode(companyId, label.scaleCode);
        const found = hit ? await repo.itemLookup(companyId, hit.code, branch, opts.listId) : null;
        if (found && !found.ok) return found;
        const list = found?.ok ? ((found.data as { items?: Record<string, unknown>[] } | null)?.items ?? []).map(mapLookupItem) : [];
        return ok({ ...offered(list.filter((i) => i.id === hit?.id), opts.use), scale: label, warnings: found?.ok ? found.warnings : [] });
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
    /** T009: the brands in use, and the suppliers an item may prefer (none for a member who may not read them). */
    listBrands: (companyId: string) => repo.listBrands(companyId),
    listSupplierOptions: (companyId: string) => repo.listSupplierOptions(companyId),
    itemImageLinks: (paths: string[]) => repo.itemImageLinks(paths),
    itemThumbs: (paths: string[]) => repo.itemThumbs(paths),

    async itemsPage(
      companyId: string,
      filters: ItemFilters,
      after: ItemCursor | null,
      opts: { costVisible: boolean; defaultListId?: string | null; branchId?: string | null; pageSize?: number; more?: boolean },
    ): Promise<ItemsPage> {
      // T007 Task 6: the warehouse scope (the shell's branch, as the reports) starts at once; the quantities of the page's stock items
      // (a service has no balance) and the cost are read beside the page's price reads, not after them
      const scope = repo.warehouseScope(companyId, opts.branchId ?? null);
      scope.catch(() => undefined);
      const categoryIds = filters.categoryId ? subtreeIds(await repo.listCategories(companyId), filters.categoryId) : undefined;
      const { rows: listed, next, extra } = await repo.listItems(companyId, {
        filters, categoryIds, after, limit: opts.pageSize ?? ITEMS_PAGE_SIZE, defaultListId: opts.defaultListId, ...(opts.more ? { more: true } : {}),
        alongside: (page) => Promise.all([
          scope.then((sc) => repo.onHand(companyId, page.filter((r) => r.kind !== "service").map((r) => r.id), sc)),
          opts.costVisible ? repo.itemCosts(companyId, page.map((r) => r.id)) : Promise.resolve(null),
          scope.then((sc) => repo.reserved(companyId, page.filter((r) => r.kind !== "service").map((r) => r.id), sc)),
        ]),
      });
      if (!extra) throw new Error("listItems did not run alongside");
      const [onHand, costs, reserved] = extra;
      const held = (id: string) => { const of = reserved.get(id); return of ? { reserved: sumDecimal([...of.values()]) ?? "0" } : {}; };
      const rows = listed.map((r) => ({ ...r, onHand: r.kind === "service" ? null : onHand.get(r.id) ?? "0", ...held(r.id) }));
      if (!costs) return { rows, next, costVisible: false };
      return { rows: rows.map((r) => ({ ...r, cost: costs.get(r.id) ?? null })), next, costVisible: true };
    },

    /** T007 Task 6: the item page's stock table (quantities only) in the shell's branch, or every warehouse of the member for null. */
    itemWarehouseBalances: (companyId: string, itemId: string, branchId: string | null): Promise<ItemWarehouseBalance[]> =>
      repo.itemWarehouseBalances(companyId, itemId, branchId),

    /** T012: what the lines of a sale may take: the available (balance less reserved, base unit) of each item in each warehouse, read under RLS. */
    async available(companyId: string, itemIds: string[], warehouseIds: string[]): Promise<{ itemId: string; warehouseId: string; available: string }[]> {
      const all = await repo.warehouseScope(companyId, null);
      const out: { itemId: string; warehouseId: string; available: string }[] = [];
      await Promise.all(warehouseIds.filter((w) => all.warehouses.has(w)).map(async (w) => {
        const one = { branchId: "one", warehouses: new Map([[w, all.warehouses.get(w)!]]) }; // narrowed to this warehouse
        const [onHand, reserved] = await Promise.all([repo.onHand(companyId, itemIds, one), repo.reserved(companyId, itemIds, one)]);
        for (const id of itemIds) out.push({ itemId: id, warehouseId: w, available: availableOf(onHand.get(id) ?? "0", reserved.get(id)?.get(w)) });
      }));
      return out;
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
    saveItem: async (i: ItemInput): Res =>
      nameKept(await repo.itemUpsert(i.companyId, compact({
        id: i.id,
        request_id: i.requestId,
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
        sale_unit_id: i.saleUnitId, purchase_unit_id: i.purchaseUnitId, is_sellable: i.isSellable, is_purchasable: i.isPurchasable,
        min_sale_price: n(i.minSalePrice), reorder_qty: n(i.reorderQty), preferred_supplier_id: i.preferredSupplierId, description: i.description,
        brand: i.brand, hs_code: i.hsCode, weight_kg: n(i.weightKg), volume_m3: n(i.volumeM3),
        units: i.units.map((u) => ({ unit_id: u.unitId, factor: Number(u.factor), barcodes: u.barcodes })),
        prices: i.prices?.map((p) => ({ price_list_id: p.priceListId, unit_id: p.unitId, price: Number(p.price) })),
      })), (id) => repo.recordedAs("items", i.companyId, id), i.code, { unique: true }),

    /**
     * T009: the two objects first, then the item takes both names in one save (item_upsert; who manages items). A save that fails leaves two objects nobody
     * names, never an item naming a picture that is not there. The files' own first bytes say what they are.
     */
    async setItemImage(i: ItemImageInput): Promise<ActionResult<{ imagePath: string; thumbPath: string }>> {
      const kinds = await Promise.all([i.image, i.thumb].map(async (f) => sniffImage(new Uint8Array(await f.slice(0, 16).arrayBuffer()))));
      if (!kinds[0] || !kinds[1] || i.image.size > ITEM_IMAGE_MAX_BYTES || i.thumb.size > ITEM_THUMB_MAX_BYTES) return fail("VALIDATION_FAILED", { errors: [{ field: "image", code: "invalid" }] });
      const image = await repo.uploadItemImage(i.companyId, i.itemId, i.image, kinds[0]);
      if (!image.ok) return image;
      const thumb = await repo.uploadItemImage(i.companyId, i.itemId, i.thumb, kinds[1]);
      if (!thumb.ok) return thumb;
      const res = await repo.itemUpsert(i.companyId, { id: i.itemId, image_path: image.data, thumb_path: thumb.data });
      return res.ok ? ok({ imagePath: image.data, thumbPath: thumb.data }) : res;
    },
    removeItemImage: (i: { companyId: string; itemId: string }): Res => repo.itemUpsert(i.companyId, { id: i.itemId, image_path: null, thumb_path: null }),

    // the barcode a press with a lost answer already gave this unit is the answer of the same id; never a second one
    generateBarcode: (i: BarcodeInput): Res => repo.barcodeGenerate(i.companyId, i.itemUnitId, i.requestId),

    saveCategory: async (i: CategoryInput): Res =>
      nameKept(await repo.itemCategoryUpsert(i.companyId, compact({ id: i.id, name_ar: i.nameAr, name_en: i.nameEn, parent_id: i.parentId, is_active: i.isActive, request_id: i.requestId })), (id) => repo.recordedAs("item_categories", i.companyId, id), i.nameAr, { unique: true, itself: (was) => was.label === i.nameAr.trim() && (was.of ?? null) === (i.parentId ?? null) }),
    saveUnit: async (i: UnitInput): Res =>
      nameKept(await repo.unitUpsert(i.companyId, compact({ id: i.id, name_ar: i.nameAr, name_en: i.nameEn, is_active: i.isActive, allows_fractions: i.allowsFractions, request_id: i.requestId })), (id) => repo.recordedAs("units", i.companyId, id), i.nameAr, { unique: true }),
    savePriceList: async (i: PriceListInput): Res =>
      nameKept(await repo.priceListUpsert(i.companyId, compact({ id: i.id, name_ar: i.nameAr, name_en: i.nameEn, is_default: i.isDefault, is_active: i.isActive, request_id: i.requestId })), (id) => repo.recordedAs("price_lists", i.companyId, id), i.nameAr, { unique: true }),

    setBranchPrice: (i: BranchPriceInput): Res =>
      repo.branchPriceSet(i.companyId, i.branchId, i.priceListId, i.itemUnitId, i.price === null ? null : Number(i.price)),

    bulkPrice: (i: BulkPriceInput): Res =>
      repo.itemPricesBulkUpdate(i.companyId, compact({ price_list_id: i.priceListId, category_id: i.categoryId }), Number(i.percent), i.requestId),

    validateImport: (i: ImportValidateInput): Res => repo.importItemsValidate(i.companyId, i.rows),
    applyImport: async (i: ImportApplyInput): Res =>
      nameRecorded(await repo.importItemsApply(i.companyId, compact({ rows: i.rows, request_id: i.requestId, file_name: i.fileName })), () => repo.recordedUnder("import_jobs", i.companyId, i.requestId)),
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
      units: Object.fromEntries(units.map((u) => [u.id, { id: u.id, nameAr: u.nameAr, nameEn: u.nameEn, allowsFractions: u.allowsFractions }])),
      batches: Object.fromEntries(batches.map((b) => [b.id, { batchNo: b.batchNo, expiryDate: b.expiryDate }])),
      warehouses: Object.fromEntries(warehouses.map((w) => [w.id, w])),
      people: Object.fromEntries(people.flatMap((p) => [[p.userId, p], [p.memberId, p]])),
    };
  }

  return {
    me: (companyId: string) => repo.me(companyId),
    /** The company's calendar day NOW, in companies.timezone, computed here on the server (a page never trusts the device's clock for it). */
    async companyDay(companyId: string): Promise<{ timezone: string; today: string }> {
      const stored = await repo.companyTimezone(companyId);
      try {
        return { timezone: stored, today: todayIso(stored) };
      } catch {
        // a zone name Intl does not know must not break every stock page: the default zone, and the data problem goes to the server log
        console.error(`inventory: companies.timezone "${stored}" is not a valid time zone (company ${companyId}); using ${DEFAULT_COMPANY_TZ}`);
        return { timezone: DEFAULT_COMPANY_TZ, today: todayIso(DEFAULT_COMPANY_TZ) };
      }
    },
    names,
    warehouses: (companyId: string) => repo.warehouses(companyId),
    /** Every normal warehouse the member can see, stopped ones too (report filters: stock can sit in a stopped warehouse). */
    warehousesWithInactive: (companyId: string) => repo.warehouses(companyId, true),
    /**
     * Where a transfer may go (I-4, O21): every active normal warehouse of the company, names only (stock_transfer_destinations), so a
     * member limited to one branch can send to another branch. Sending still needs the permission over the SOURCE branch, receiving
     * over the destination (the RPCs decide). If the read is refused, the warehouses the member can see.
     */
    transferDestinations: async (companyId: string): Promise<WarehouseOption[]> => {
      const r = await repo.transferDestinations(companyId);
      return r.ok ? r.data : repo.warehouses(companyId);
    },
    /**
     * A transfer's names with the destinations of other branches added (the member's sent transfers name where they went), from the
     * list the page already read with transferDestinations: one read per page (R53). A name the page has wins.
     */
    withDestinationNames: (names: DocNames, destinations: readonly WarehouseOption[]): DocNames =>
      destinations.length ? { ...names, warehouses: { ...Object.fromEntries(destinations.map((w) => [w.id, w])), ...names.warehouses } } : names,
    /**
     * Who may be asked for a PIN: role grants inventory.adjust over the branch, minus everyone the RPC refuses for this document and
     * that the caller can know: the caller, the draft's makers, and on a reversal the original poster and approver (R37 m-2). Whether
     * an approver has set a PIN is not readable (company_members.pin_hash has no column grant): that refusal reads as a wrong PIN.
     */
    approvers: async (companyId: string, branchId: string, exclude: { userIds?: string[]; memberIds?: string[] } = {}) => {
      const people = await repo.people(companyId);
      const users = new Set(exclude.userIds ?? []);
      const out = new Set([...(exclude.memberIds ?? []), ...people.filter((p) => users.has(p.userId)).map((p) => p.memberId)]);
      return (await repo.approvers(companyId, branchId, "inventory.adjust")).filter((a) => !out.has(a.memberId));
    },

    /**
     * The count review (R46, T014): the difference the post WILL make of each counted line, what moved after it was counted, and the tills to
     * check first. Computed by the database with the post's own figures (stock_count_review); the post computes them again under its locks.
     * Empty while counting is blind.
     */
    async countReview(companyId: string, countId: string): Promise<ActionResult<CountReview>> {
      const r = await repo.countReview(companyId, countId);
      return r.ok ? ok(countReviewFromRpc(r.data)) : r;
    },
    lateCounts: repo.lateCounts,
    itemStock: (companyId: string, itemId: string, warehouseId: string) => repo.itemStock(companyId, itemId, warehouseId),

    transfers: repo.transfers, transfer: repo.transfer,
    counts: repo.counts, count: repo.count,
    adjustments: repo.adjustments, adjustment: repo.adjustment,
    openings: repo.openings, opening: repo.opening,

    // ---------------------------------------------------------------- transfers
    saveTransfer: async (i: TransferSaveInput): Res =>
      nameRecorded(await repo.transferSaveDraft(i.companyId, compact({
        id: i.id, request_id: i.id ? undefined : i.requestId, source_warehouse_id: i.sourceWarehouseId, dest_warehouse_id: i.destWarehouseId,
        note: i.note ?? (i.id ? null : undefined), staged: i.staged, doc_date: i.docDate,
        lines: i.lines.map((l) => compact({ item_id: l.itemId, unit_id: l.unitId, qty: l.qty, batch_id: l.batchId, note: l.note })),
      })), () => repo.recordedUnder("stock_transfers", i.companyId, i.requestId ?? "")),

    async sendTransfer(i: TransferSendInput): Res {
      // the RPC has no version argument: compare the page's updated_at with the row's, so a draft another session saved is not sent unseen
      if (i.expectedUpdatedAt) {
        const now = await repo.transferUpdatedAt(i.companyId, i.transferId);
        if (now !== null && now !== i.expectedUpdatedAt) return fail("VALIDATION_FAILED", { errors: [{ field: "version", code: "stale" }] });
      }
      const res = await repo.transferSend(i.companyId, i.transferId);
      const st = !res.ok ? (res.detail as { status?: string } | undefined)?.status : undefined;
      if (!res.ok && res.code === "DOCUMENT_NOT_DRAFT" && (st === "sent" || st === "received")) return ok({ id: i.transferId, status: st, alreadyDone: true });
      return res;
    },

    receiveTransfer: (i: TransferReceiveInput): Res =>
      repo.transferReceive(i.companyId, i.transferId, {
        request_id: i.requestId, ...(i.docDate ? { doc_date: i.docDate } : {}),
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
    startCount: async (i: CountStartInput): Res =>
      nameRecorded(await repo.countStart(i.companyId, i.warehouseId, compact({ request_id: i.requestId, note: i.note, category_id: i.categoryId, item_ids: i.itemIds })), () => repo.recordedUnder("stock_counts", i.companyId, i.requestId ?? "")),
    recordCount: (i: CountRecordInput): Res =>
      repo.countRecord(i.companyId, i.countId, {
        request_id: i.requestId, lines: i.lines.map((l) => compact({ item_id: l.itemId, batch_id: l.batchId, counted_qty: l.countedQty })),
      }),
    submitCount: async (i: CountIdInput): Res => doneIf(await repo.countSubmit(i.companyId, i.countId), i.countId, ["submitted", "posted"]),
    postCount: async (i: CountIdInput): Res => doneIf(await repo.countPost(i.companyId, i.countId), i.countId, ["posted"]),
    cancelCount: async (i: CountCancelInput): Res => doneIf(await repo.countCancel(i.companyId, i.countId, i.reason ?? null), i.countId, ["cancelled"]),

    // ---------------------------------------------------------------- write-offs
    saveAdjustment: async (i: AdjustmentSaveInput): Res =>
      nameRecorded(await repo.adjustmentSaveDraft(i.companyId, compact({
        id: i.id, request_id: i.id ? undefined : i.requestId, warehouse_id: i.warehouseId, reason: i.reason, note: i.note ?? (i.id ? null : undefined), doc_date: i.docDate,
        lines: i.lines.map((l) => compact({ item_id: l.itemId, unit_id: l.unitId, qty: l.qty, batch_id: l.batchId, reason: l.reason, note: l.note })),
      })), () => repo.recordedUnder("stock_adjustments", i.companyId, i.requestId ?? "")),
    // a retry after a lost answer finds the draft already cancelled: that is done, not an error (final fix wave, UI minor 8)
    cancelAdjustment: async (i: AdjustmentCancelInput): Res =>
      doneIf(await repo.adjustmentCancel(i.companyId, i.adjustmentId, i.reason ?? null), i.adjustmentId, ["cancelled"]),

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

    // ---------------------------------------------------------------- manual vouchers (side task SV)
    /** The list for one direction (newest first, the caller's branches only; `branchId` narrows to the current branch, R42). */
    async vouchers(companyId: string, f: VoucherFilters): Promise<ActionResult<VoucherList>> {
      const res = await repo.voucherList(companyId, compact({
        direction: f.direction, status: f.status, branch_id: f.branchId, warehouse_id: f.warehouseId, limit: f.limit, offset: f.offset,
      }));
      return res.ok ? ok(readVoucherList(res.data)) : res;
    },
    async voucher(companyId: string, id: string): Promise<ActionResult<VoucherDetail>> {
      const res = await repo.voucherGet(companyId, id);
      if (!res.ok) return res;
      const d = readVoucherDetail(res.data);
      return d ? ok(d) : fail("NOT_FOUND");
    },
    /** T011: the stock slips under these filters (the list, a document's own, one slip with its lines, a shift's sales). */
    async slips(companyId: string, f: SlipFilters): Promise<ActionResult<SlipList>> {
      const res = await repo.slips(companyId, slipRpcFilters(f));
      return res.ok ? ok(readSlips(res.data)) : res;
    },
    /** One slip with its lines; NOT_FOUND when there is none, or it is in a warehouse the member does not see. */
    async slip(companyId: string, k: SlipKey): Promise<ActionResult<SlipRow>> {
      const res = await repo.slips(companyId, slipRpcFilters({ sourceId: k.sourceId, sourceType: k.sourceType, warehouseId: k.warehouseId, direction: k.direction, lines: true, limit: 1 }));
      if (!res.ok) return res;
      const row = readSlips(res.data).rows[0];
      return row ? ok(row) : fail("NOT_FOUND");
    },
    // ---------------------------------------------------------------- deliveries (T012)
    /** What is left of an invoice, by warehouse. */
    async deliveryLoad(companyId: string, invoiceId: string): Promise<ActionResult<DeliveryLoad>> {
      const res = await repo.deliveryLoad(companyId, invoiceId);
      if (!res.ok) return res;
      const d = readDeliveryLoad(res.data);
      return d ? ok(d) : fail("NOT_FOUND");
    },
    async undelivered(companyId: string, f: UndeliveredFilters): Promise<ActionResult<UndeliveredList>> {
      const res = await repo.undelivered(companyId, undeliveredRpcFilters(f));
      return res.ok ? ok(readUndelivered(res.data)) : res;
    },
    deliveryNote: async (companyId: string, id: string) => (await repo.deliveryNotes(companyId, { id }))[0] ?? null,
    /** A receipt paper of a purchase (T013), under RLS. */
    receiptNote: repo.receiptNote,
    invoiceNotes: (companyId: string, invoiceId: string) => repo.deliveryNotes(companyId, { invoiceId }),
    /** delivery_note_post: {id, number}; a repeat after a lost answer is the first note. */
    async postDelivery(i: DeliveryNoteInput): Promise<ActionResult<{ id: string; number: string }>> {
      const res = await nameRecorded(await repo.deliveryNotePost(i.companyId, compact({
        request_id: i.requestId, invoice_id: i.invoiceId, warehouse_id: i.warehouseId, note_date: i.noteDate, receiver_name: i.receiverName, notes: i.notes,
        lines: i.lines.map((l) => compact({ invoice_line_id: l.invoiceLineId, qty: l.qty, batches: l.batches?.map((b) => ({ batch_id: b.batchId, qty: b.qty })) })),
      })), () => repo.recordedUnder("delivery_notes", i.companyId, i.requestId));
      if (!res.ok) return res;
      const d = res.data as { id: string; number: string };
      return ok({ id: d.id, number: d.number }, res.warnings);
    },
    // a retry after a lost answer finds the note already reversed: that is done, not an error
    reverseDelivery: async (i: { companyId: string; noteId: string; reason: string; requestId: string }): Res =>
      doneIf(await repo.deliveryNoteReverse(i.companyId, i.noteId, i.reason, i.requestId), i.noteId, ["reversed"]),

    // ---------------------------------------------------------------- receipts of purchases (T013)
    /** What is still to arrive of a purchase, by warehouse. */
    async receiptLoad(companyId: string, invoiceId: string): Promise<ActionResult<ReceiptLoad>> {
      const res = await repo.receiptLoad(companyId, invoiceId);
      if (!res.ok) return res;
      const d = readReceiptLoad(res.data);
      return d ? ok(d) : fail("NOT_FOUND");
    },
    async unreceived(companyId: string, f: UnreceivedFilters): Promise<ActionResult<UnreceivedList>> {
      const res = await repo.unreceived(companyId, unreceivedRpcFilters(f));
      return res.ok ? ok(readUnreceived(res.data)) : res;
    },
    /** receipt_note_post: {id, number}, and the new sale prices to look at (the server gives them to who sees costs alone); a repeat after a lost answer is the first note. */
    async postReceipt(i: ReceiptNoteInput): Promise<ActionResult<{ id: string; number: string; suggestions: PriceSuggestion[] }>> {
      const res = await nameRecorded(await repo.receiptNotePost(i.companyId, compact({
        request_id: i.requestId, invoice_id: i.invoiceId, warehouse_id: i.warehouseId, note_date: i.noteDate, delivered_by: i.deliveredBy, notes: i.notes,
        lines: i.lines.map((l) => compact({ invoice_line_id: l.invoiceLineId, unit_id: l.unitId, qty: l.qty, batch_no: l.batchNo, expiry_date: l.expiryDate })),
      })), () => repo.recordedUnder("receipt_notes", i.companyId, i.requestId));
      if (!res.ok) return res;
      const d = res.data as { id: string; number: string; price_suggestions?: PriceSuggestion[] | null };
      return ok({ id: d.id, number: d.number, suggestions: Array.isArray(d.price_suggestions) ? d.price_suggestions : [] }, res.warnings);
    },
    /**
     * The note a request made; null = none, and that is proven: receipt_load names every note of the purchase, whoever asks, and this member looked into each of them. One
     * that could not be seen (a right taken away meanwhile, a list cut short) proves nothing, and is not called «none».
     */
    async receiptUnder(companyId: string, invoiceId: string, requestId: string): Promise<ActionResult<{ recorded: RequestNote | null }>> {
      const [seen, load] = await Promise.all([repo.receiptRequests(companyId, invoiceId), repo.receiptLoad(companyId, invoiceId)]);
      const note = seen.find((n) => n.requestId === requestId);
      if (note) return ok({ recorded: { id: note.id, label: note.label, status: note.status, goods: await repo.receiptGoods(companyId, note.id) } });
      if (!load.ok) return load;
      const all = (load.data as { notes?: { id: string }[] } | null)?.notes;
      return Array.isArray(all) && all.every((n) => seen.some((x) => x.id === n.id)) ? ok({ recorded: null }) : fail("UNKNOWN", { reason: "unproven" });
    },
    reverseReceipt: async (i: { companyId: string; noteId: string; reason: string; requestId: string }): Res =>
      doneIf(await repo.receiptNoteReverse(i.companyId, i.noteId, i.reason, i.requestId), i.noteId, ["reversed"]),

    /** Who may have recorded a slip, by user id. */
    people: (companyId: string) => repo.people(companyId),
    async voucherReasons(companyId: string, f: { direction?: VoucherDirection; activeOnly?: boolean } = {}): Promise<ActionResult<VoucherReason[]>> {
      const res = await repo.voucherReasonList(companyId, compact({ direction: f.direction, active_only: f.activeOnly }));
      return res.ok ? ok(readVoucherReasons(res.data)) : res;
    },
    /** The cost a receipt line starts from: the item's average cost per BASE unit, null when no cost is known. Cost holders only (checked, then RLS). */
    async itemAverageCost(companyId: string, itemId: string): Promise<ActionResult<{ avgCostBase: string | null }>> {
      if (!(await repo.hasPermission(companyId, "inventory.cost.view"))) return fail("INSUFFICIENT_PERMISSION", { code: "cost_restricted" });
      const c = (await inv.itemCosts(companyId, [itemId])).get(itemId);
      // "no known cost" is the database's own rule: an average of 0 and no last cost
      return ok({ avgCostBase: c && (new Decimal(c.avg).gt(0) || c.last !== null) ? c.avg : null });
    },
    /** The averages of several items per base unit (null = no known cost), for the editor of a draft a cost holder opens. The caller asks only when cost_visible. */
    async itemAverageCosts(companyId: string, itemIds: string[]): Promise<Record<string, string | null>> {
      const costs = await inv.itemCosts(companyId, [...new Set(itemIds)]);
      return Object.fromEntries(itemIds.map((id) => {
        const c = costs.get(id);
        return [id, c && (new Decimal(c.avg).gt(0) || c.last !== null) ? c.avg : null];
      }));
    },
    /**
     * Save a draft. unitCost travels only when the screen has it (the screen never builds one for a member without the cost permission,
     * and the RPC refuses it for anyone else): a receipt line's explicit cost per entered unit.
     */
    saveVoucher: async (i: VoucherSaveInput): Res =>
      nameRecorded(await repo.voucherSaveDraft(i.companyId, compact({
        id: i.id, request_id: i.id ? undefined : i.requestId, direction: i.direction, warehouse_id: i.warehouseId, reason_id: i.reasonId, note: i.note, doc_date: i.docDate,
        lines: i.lines.map((l) => compact({
          item_id: l.itemId, unit_id: l.unitId, qty: l.qty, note: l.note, batch_id: i.direction === "issue" ? l.batchId : undefined,
          batch_no: i.direction === "receipt" ? l.batchNo : undefined, expiry_date: i.direction === "receipt" ? l.expiryDate : undefined,
          unit_cost: i.direction === "receipt" ? l.unitCost : undefined,
        })),
      })), () => repo.recordedUnder("stock_vouchers", i.companyId, i.requestId ?? "")),
    // a retry after a lost answer finds the voucher already posted / cancelled: that is done, not an error
    postVoucher: async (i: VoucherPostInput): Res => doneIf(await repo.voucherPost(i.companyId, i.voucherId, i.requestId), i.voucherId, ["posted"]),
    cancelVoucher: async (i: VoucherCancelInput): Res => doneIf(await repo.voucherCancel(i.companyId, i.voucherId, i.reason ?? null), i.voucherId, ["cancelled"]),
    saveVoucherReason: async (i: VoucherReasonInput): Res =>
      nameKept(await repo.voucherReasonUpsert(i.companyId, compact({ id: i.id, direction: i.id ? undefined : i.direction, name_ar: i.nameAr, name_en: i.nameEn, account_id: i.accountId, is_active: i.isActive, request_id: i.requestId })), (id) => repo.recordedAs("stock_voucher_reasons", i.companyId, id), i.nameAr, { unique: true }),

    // ---------------------------------------------------------------- opening stock
    validateOpening(i: OpeningValidateInput): Res {
      const errors = openingDecimals(i.rows);
      // answered in the RPC's own shape, so the screen marks the rows the same way
      if (errors.length) return Promise.resolve(ok({ valid: false, errors, rows: i.rows.length, items: 0, entry_date: null, truncated: false }));
      return repo.openingStockValidate(i.companyId, openingRows(i.rows));
    },
    async applyOpening(i: OpeningApplyInput): Res {
      const errors = openingDecimals(i.rows);
      if (errors.length) return fail("VALIDATION_FAILED", { errors });
      return nameRecorded(await repo.openingStockApply(i.companyId, { request_id: i.requestId, rows: openingRows(i.rows) }), () => repo.recordedUnder("stock_openings", i.companyId, i.requestId));
    },
    undoOpening: async (i: OpeningUndoInput): Res => doneIf(await repo.openingStockUndo(i.companyId, i.openingId, i.reason), i.openingId, ["undone"]),
  };
}

/** A status step retried after an unknown outcome: DOCUMENT_NOT_DRAFT with the status the step leads to means it already happened. */
function doneIf(res: ActionResult<Json>, id: string, statuses: string[]): ActionResult<Json> {
  const st = !res.ok ? (res.detail as { status?: string } | undefined)?.status : undefined;
  if (!res.ok && res.code === "DOCUMENT_NOT_DRAFT" && st && statuses.includes(st)) return ok({ id, status: st, alreadyDone: true });
  return res;
}

/** Empty optional cells are left out (the RPC reads a present key as given). */
/**
 * R47: opening quantities keep 3 decimals for every unit until O22 (the RPC itself allows 6). Only that rule is checked here,
 * per row (rows from 1, as the RPC names them); a malformed number is left to the RPC to name.
 */
function openingDecimals(rows: OpeningValidateInput["rows"]): { row: number; field: string; code: string }[] {
  return rows.flatMap((r, i) => {
    const q = parseQuantity(r.qty, { decimals: 3 });
    return !q.ok && q.problem === "decimals" ? [{ row: i + 1, field: "qty", code: "decimals" }] : [];
  });
}
function openingRows(rows: OpeningValidateInput["rows"]): Json {
  return rows.map((r) => compact({
    warehouse_code: r.warehouse_code, item_code: r.item_code, unit: r.unit, qty: r.qty, unit_cost: r.unit_cost,
    batch_no: r.batch_no || undefined, expiry_date: r.expiry_date || undefined,
  }));
}

export const stockService = makeStockService(stockRepo, inventoryRepo);
export type StockService = typeof stockService;

// ====================================================================== inventory reports (T003 Task 9c)
export type ReportRead =
  | { status: "ok"; view: ReportView; item: { code: string; nameAr: string; nameEn: string | null } | null; capped: boolean }
  /** the cost-only report for a member without inventory.cost.view (never asked), or the RPC's cost_restricted */
  | { status: "restricted" }
  /** the item card without an item code */
  | { status: "needItem" }
  | { status: "itemNotFound"; code: string }
  | { status: "error"; result: ActionResult<unknown> };

export function makeReportService(repo: ReportRepo) {
  async function once(kind: InventoryReport, companyId: string, q: ReportQuery, o: { branchId: string | null; costView: boolean; limit: number }): Promise<ReportRead> {
    const def = REPORT_DEFS[kind];
    // hide by not fetching: the valuation is not asked for a member without the permission (owner decision)
    if (def.cost === "only" && !o.costView) return { status: "restricted" };
    let item: { id: string; code: string; nameAr: string; nameEn: string | null } | null = null;
    if (def.filters.includes("item") && q.itemCode) {
      // the code as stored first (the item page's link), then its Latin-digit form (typed by hand on an Arabic keypad)
      item = (await repo.itemByCode(companyId, q.itemCode)) ?? (q.itemCodeLatin ? await repo.itemByCode(companyId, q.itemCodeLatin) : null);
      if (!item) return { status: "itemNotFound", code: q.itemCode };
    }
    if (def.itemRequired && !item) return { status: "needItem" };
    const res = await repo.run(def.rpc, companyId, rpcFilters(kind, q, { branchId: o.branchId, itemId: item?.id, limit: o.limit }) as Json);
    if (!res.ok) {
      if (res.code === "INSUFFICIENT_PERMISSION" && (res.detail as { code?: string } | undefined)?.code === "cost_restricted") return { status: "restricted" };
      return { status: "error", result: res };
    }
    const view = toView(kind, res.data, o.costView);
    return { status: "ok", view, item: item && { code: item.code, nameAr: item.nameAr, nameEn: item.nameEn }, capped: view.truncated };
  }

  return {
    /** One page for the screen: paged reports SCREEN_LIMIT rows with a next page, the exception lists LIST_LIMIT rows (cap shown). */
    read: (kind: InventoryReport, companyId: string, q: ReportQuery, o: { branchId: string | null; costView: boolean }) =>
      once(kind, companyId, q, { ...o, limit: REPORT_DEFS[kind].paged ? SCREEN_LIMIT : LIST_LIMIT }),

    /**
     * The export: a paged report follows its `next` from the first page (the page's own `after` is ignored) up to CSV_ROWS_CAP rows; an
     * exception list is one answer of CSV_LIST_LIMIT rows. `capped` = the export does not hold everything (said in the file).
     */
    csv: async (kind: InventoryReport, companyId: string, q: ReportQuery, o: { branchId: string | null; costView: boolean }): Promise<ReportRead> => {
      const def = REPORT_DEFS[kind];
      if (!def.paged) return once(kind, companyId, q, { ...o, limit: CSV_LIST_LIMIT });
      const first = await once(kind, companyId, { ...q, after: undefined }, { ...o, limit: 5000 });
      if (first.status !== "ok") return first;
      let view = first.view;
      let last: ReportView = first.view;
      while (last.truncated && "next" in last && last.next && view.rows.length < CSV_ROWS_CAP) {
        const page = await once(kind, companyId, { ...q, after: last.next }, { ...o, limit: 5000 });
        if (page.status !== "ok") return page;
        last = page.view;
        view = { ...view, rows: [...view.rows, ...last.rows] } as ReportView;
      }
      return { status: "ok", view: { ...view, truncated: last.truncated } as ReportView, item: first.item, capped: last.truncated };
    },
    negativeStockAllowed: (companyId: string) => repo.negativeStockAllowed(companyId),
    /** The item of a code typed in a filter: as stored, else with its digits made Latin. */
    itemByCode: async (companyId: string, code: string) => (await repo.itemByCode(companyId, code)) ?? (latinDigits(code) !== code ? repo.itemByCode(companyId, latinDigits(code)) : null),
  };
}

export const reportService = makeReportService(reportRepo);
export type ReportService = typeof reportService;

/** Why a filter of the slips list is refused; its words are inventory.slips.filters.<code>. */
export type SlipRefusal = "invalid" | "toBeforeFrom" | "otherWarehouse" | "noItem";
/**
 * What the address of the stock slips list asks for, checked the same way for the page and for its Excel file: `filters` is what stockService.slips
 * takes; with anything in `refused` nothing may be read. The warehouses are those of the shell's branch.
 */
export async function askSlips(companyId: string, sp: Record<string, string | string[] | undefined>, branchId: string | null) {
  const { query, errors, raw, filtered } = slipQuery(sp);
  const [all, item] = await Promise.all([stockService.warehousesWithInactive(companyId), query.itemCode ? reportService.itemByCode(companyId, query.itemCode) : Promise.resolve(null)]);
  const warehouses = all.filter((w) => !branchId || w.branchId === branchId);
  const refused: Partial<Record<SlipFilterKey | "after", SlipRefusal>> = { ...errors };
  if (errors.to && query.to) refused.to = "toBeforeFrom";
  if (query.warehouseId && !warehouses.some((w) => w.id === query.warehouseId)) refused.warehouse = "otherWarehouse";
  if (query.itemCode && !item) refused.item = "noItem";
  const { itemCode: _code, ...asked } = query;
  void _code;
  const filters: SlipFilters = { ...asked, itemId: item?.id, branchId };
  return { query, raw, filtered, refused, filters, warehouses };
}

/** What the address of «مبيعات لم تُسلَّم» asks for, checked the same way for the page and for its Excel file, as askSlips. */
export async function askUndelivered(companyId: string, sp: Record<string, string | string[] | undefined>, branchId: string | null) {
  const { query, errors, filtered } = undeliveredQuery(sp);
  const [all, item] = await Promise.all([stockService.warehousesWithInactive(companyId), query.itemCode ? reportService.itemByCode(companyId, query.itemCode) : Promise.resolve(null)]);
  const warehouses = all.filter((w) => !branchId || w.branchId === branchId);
  const refused: Partial<Record<UndeliveredFilterKey | "after", Exclude<SlipRefusal, "toBeforeFrom">>> = { ...errors };
  if (query.warehouseId && !warehouses.some((w) => w.id === query.warehouseId)) refused.warehouse = "otherWarehouse";
  if (query.itemCode && !item) refused.item = "noItem";
  const first = (k: string) => { const v = sp[k]; return (Array.isArray(v) ? v[0] : v)?.trim() || undefined; };
  const raw = { warehouse: first("warehouse"), customer: first("customer"), item: first("item"), days: first("days") };
  const filters: UndeliveredFilters = { branchId, warehouseId: query.warehouseId, customerId: query.customerId, itemId: item?.id, minDays: query.minDays, after: query.after };
  return { query, raw, filtered, refused, filters, warehouses };
}

/** What the address of «مشتريات لم تُستلم» asks for, checked the same way for the page and for its Excel file, as askSlips. */
export async function askUnreceived(companyId: string, sp: Record<string, string | string[] | undefined>, branchId: string | null) {
  const { query, errors, filtered } = unreceivedQuery(sp);
  const [all, item] = await Promise.all([stockService.warehousesWithInactive(companyId), query.itemCode ? reportService.itemByCode(companyId, query.itemCode) : Promise.resolve(null)]);
  const warehouses = all.filter((w) => !branchId || w.branchId === branchId);
  const refused: Partial<Record<UnreceivedFilterKey | "after", Exclude<SlipRefusal, "toBeforeFrom">>> = { ...errors };
  if (query.warehouseId && !warehouses.some((w) => w.id === query.warehouseId)) refused.warehouse = "otherWarehouse";
  if (query.itemCode && !item) refused.item = "noItem";
  const first = (k: string) => { const v = sp[k]; return (Array.isArray(v) ? v[0] : v)?.trim() || undefined; };
  const raw = { warehouse: first("warehouse"), supplier: first("supplier"), item: first("item"), days: first("days") };
  const filters: UnreceivedFilters = { branchId, warehouseId: query.warehouseId, supplierId: query.supplierId, itemId: item?.id, minDays: query.minDays, after: query.after };
  return { query, raw, filtered, refused, filters, warehouses };
}

// ====================================================================== inventory settings (T003 9c)
/** Which roles each overridable permission may be set for (role_override_set: never the owner; items/prices manage for branch managers only). */
export const OVERRIDE_ROLES: Record<(typeof OVERRIDABLE_PERMISSIONS)[number], readonly string[]> = {
  "inventory.cost.view": ["branch_manager", "cashier", "storekeeper", "accountant", "external_accountant", "hr"],
  "inventory.items.manage": ["branch_manager"],
  "inventory.prices.manage": ["branch_manager"],
  "pos.price.override": ["branch_manager", "cashier", "storekeeper", "accountant", "external_accountant", "hr"],
  "sales.discount.approve": ["branch_manager", "cashier", "storekeeper", "accountant", "external_accountant", "hr"],
  // side task SV: any role but the owner, like the cost permission (role_override_set)
  "inventory.voucher.post": ["branch_manager", "cashier", "storekeeper", "accountant", "external_accountant", "hr"],
  "inventory.delivery.post": ["branch_manager", "cashier", "storekeeper", "accountant", "external_accountant", "hr"],
  "inventory.receipt.post": ["branch_manager", "cashier", "storekeeper", "accountant", "external_accountant", "hr"],
};
export type PermissionCell = { role: string; permission: string; granted: boolean; byDefault: boolean; overridden: boolean };

export function makeSettingsService(repo: SettingsRepo) {
  return {
    /** The effective grant of each (role, overridable permission) pair the RPC accepts: the override when there is one, else the default. */
    permissionMatrix: async (companyId: string) => {
      const m = await repo.permissionMatrix(companyId);
      const cells: PermissionCell[] = [];
      for (const permission of OVERRIDABLE_PERMISSIONS) {
        for (const role of OVERRIDE_ROLES[permission]) {
          const byDefault = m.defaults.some((d) => d.role === role && d.permission === permission);
          const o = m.overrides.find((x) => x.role === role && x.permission === permission);
          cells.push({ role, permission, byDefault, granted: o ? o.granted : byDefault, overridden: !!o && o.granted !== byDefault });
        }
      }
      return { roles: m.roles.filter((r) => r.code !== "owner"), cells };
    },
    setPermission: (i: { companyId: string; role: string; permission: string; granted: boolean }) => repo.roleOverrideSet(i.companyId, i.role, i.permission, i.granted),
    setNegativeStock: (i: { companyId: string; allowed: boolean }) => repo.setNegativeStock(i.companyId, i.allowed),
  };
}
export const settingsService = makeSettingsService(settingsRepo);
