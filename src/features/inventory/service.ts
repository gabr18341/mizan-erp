import "server-only";
import { fail, ok } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { scaleLabelRejected } from "@/lib/inventory/ean13";
import { subtreeIds } from "@/lib/inventory/category-tree";
import type { Json } from "@/types/database";
import type { Currency, ItemCursor, ItemDetail, ItemFilters, ItemKind, ItemsPage, LookupItem, LookupResult, PriceListRow } from "@/types/inventory";
import { inventoryRepo } from "./repository";
import type { InventoryRepo } from "./repository";
import type {
  BarcodeInput, BranchPriceInput, BulkPriceInput, CategoryInput, ImportApplyInput, ImportValidateInput, ItemInput, PriceListInput, UnitInput,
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
