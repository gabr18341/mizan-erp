import "server-only";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import { createServerClient } from "@/lib/supabase/server";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult, Warning } from "@/lib/actions/result";
import type { Database, Json } from "@/types/database";
import type {
  BranchPriceDetail, CategoryRow, Currency, ItemCost, ItemCursor, ItemDetail, ItemFilters, ItemKind, ItemListRow, ItemPriceDetail,
  ItemUnitDetail, PriceListRow, TaxOption, UnitRow,
} from "@/types/inventory";

type Db = SupabaseClient<Database>;
type Rpc = { data: Json | null; error: PostgrestError | null; status?: number };

/**
 * Runs one RPC with the user's session client (RLS and in-RPC authorization apply). Warnings the RPC returns inside its payload
 * (`warnings: [{code, ...}]`, e.g. RATE_STALE) are lifted into the ActionResult.
 */
async function call(run: (db: Db) => PromiseLike<Rpc>): Promise<ActionResult<Json>> {
  const db = await createServerClient();
  const { data, error, status } = await run(db);
  if (error) {
    const mapped = toActionError({ ...error, status });
    // Never log arguments or details: they can hold names and prices.
    if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
    return fail(mapped.code, mapped.detail);
  }
  const raw = (data as { warnings?: unknown } | null)?.warnings;
  const warnings: Warning[] = Array.isArray(raw)
    ? raw.filter((w): w is { code: string } => !!w && typeof (w as { code?: unknown }).code === "string").map((w) => ({ code: w.code, detail: w }))
    : [];
  return ok(data ?? null, warnings);
}

function readFailed(what: string, error: { code?: string }): never {
  console.error("read failed", { what, code: error.code });
  throw new Error(`read failed: ${what}`);
}

/** A numeric as the API returns it (number or string) in plain decimal text without trailing zeros: 24.000000 -> "24". */
export function plain(v: number | string | null | undefined): string | null {
  if (v === null || v === undefined) return null;
  const s = String(v);
  if (!s.includes(".")) return s;
  return s.replace(/0+$/, "").replace(/\.$/, "");
}

/** The PostgREST `or` filter for "after (name, id)": name_ar greater, or equal with a greater id. Values are double-quoted. */
export function afterFilter(c: ItemCursor): string {
  const q = `"${c.name.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"`;
  return `name_ar.gt.${q},and(name_ar.eq.${q},id.gt.${c.id})`;
}

const ITEM_COLS = "id,code,name_ar,name_en,kind,category_id,base_unit_id,price_currency,track_batches,is_weighed,is_active,min_stock";

/** One function per catalog RPC (TRD 03 §5) and per read, same name in camelCase. */
export const inventoryRepo = {
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  // ------------------------------------------------------------------ RPCs
  itemUpsert: (companyId: string, item: Json) => call((db) => db.rpc("item_upsert", { p_company_id: companyId, p_item: item })),
  itemPricesBulkUpdate: (companyId: string, scope: Json, percent: number) =>
    call((db) => db.rpc("item_prices_bulk_update", { p_company_id: companyId, p_scope: scope, p_percent: percent })),
  priceListUpsert: (companyId: string, priceList: Json) =>
    call((db) => db.rpc("price_list_upsert", { p_company_id: companyId, p_price_list: priceList })),
  branchPriceSet: (companyId: string, branchId: string, priceListId: string, itemUnitId: string, price: number | null) =>
    call((db) => db.rpc("branch_price_set", {
      p_company_id: companyId, p_branch_id: branchId, p_price_list_id: priceListId, p_item_unit_id: itemUnitId,
      p_price: price as number, // null deletes the branch price (the RPC accepts it; the generated type does not model nullable arguments)
    })),
  barcodeGenerate: (companyId: string, itemUnitId: string) =>
    call((db) => db.rpc("barcode_generate", { p_company_id: companyId, p_item_unit_id: itemUnitId })),
  itemCategoryUpsert: (companyId: string, category: Json) =>
    call((db) => db.rpc("item_category_upsert", { p_company_id: companyId, p_category: category })),
  unitUpsert: (companyId: string, unit: Json) => call((db) => db.rpc("unit_upsert", { p_company_id: companyId, p_unit: unit })),
  importItemsValidate: (companyId: string, rows: Json) =>
    call((db) => db.rpc("import_items_validate", { p_company_id: companyId, p_rows: rows })),
  importItemsApply: (companyId: string, rows: Json) =>
    call((db) => db.rpc("import_items_apply", { p_company_id: companyId, p_rows: rows })),
  itemLookup: (companyId: string, query: string, branchId: string, priceListId?: string) =>
    call((db) => db.rpc("item_lookup", {
      p_company_id: companyId, p_query: query, p_branch_id: branchId, ...(priceListId ? { p_price_list_id: priceListId } : {}),
    })),
  scaleBarcodeParse: (companyId: string, barcode: string) =>
    call((db) => db.rpc("scale_barcode_parse", { p_company_id: companyId, p_barcode: barcode })),

  // ------------------------------------------------------------------ table reads (RLS decides what is visible)
  async listCategories(companyId: string): Promise<CategoryRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("item_categories").select("id,parent_id,name_ar,name_en,is_active").eq("company_id", companyId).order("name_ar");
    if (error) readFailed("item_categories", error);
    return (data ?? []).map((c) => ({ id: c.id, parentId: c.parent_id, nameAr: c.name_ar, nameEn: c.name_en, isActive: c.is_active }));
  },

  async listUnits(companyId: string): Promise<UnitRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("units").select("id,name_ar,name_en,is_active").eq("company_id", companyId).order("name_ar");
    if (error) readFailed("units", error);
    return (data ?? []).map((u) => ({ id: u.id, nameAr: u.name_ar, nameEn: u.name_en, isActive: u.is_active }));
  },

  async listPriceLists(companyId: string): Promise<PriceListRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("price_lists").select("id,name_ar,name_en,is_default,is_active").eq("company_id", companyId).order("created_at");
    if (error) readFailed("price_lists", error);
    return (data ?? []).map((l) => ({ id: l.id, nameAr: l.name_ar, nameEn: l.name_en, isDefault: l.is_default, isActive: l.is_active }));
  },

  async listTaxes(companyId: string): Promise<TaxOption[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("taxes").select("id,name_ar,rate,is_active").eq("company_id", companyId).order("created_at");
    if (error) readFailed("taxes", error);
    return (data ?? []).map((t) => ({ id: t.id, nameAr: t.name_ar, rate: plain(t.rate) ?? "0", isActive: t.is_active }));
  },

  /** A page of items after `after` (keyset on name, id). Reads ONE extra row to know whether another page exists. Never reads cost. */
  async listItems(
    companyId: string,
    opts: { filters: ItemFilters; categoryIds?: string[]; after?: ItemCursor | null; limit: number; defaultListId?: string | null },
  ): Promise<{ rows: ItemListRow[]; next: ItemCursor | null }> {
    const db = await createServerClient();
    let q = db.from("items").select(ITEM_COLS).eq("company_id", companyId);
    const status = opts.filters.status ?? "active";
    if (status === "active") q = q.eq("is_active", true);
    if (status === "inactive") q = q.eq("is_active", false);
    if (opts.filters.kind) q = q.eq("kind", opts.filters.kind);
    if (opts.categoryIds) q = q.in("category_id", opts.categoryIds);
    if (opts.after) q = q.or(afterFilter(opts.after));
    const { data, error } = await q.order("name_ar").order("id").limit(opts.limit + 1);
    if (error) readFailed("items", error);
    const all = data ?? [];
    const page = all.slice(0, opts.limit);
    const ids = page.map((r) => r.id);

    // the default list's price of each item's base unit
    const basePrice = new Map<string, string>();
    if (ids.length && opts.defaultListId) {
      const [units, prices] = await Promise.all([
        db.from("item_units").select("id,item_id,unit_id").eq("company_id", companyId).in("item_id", ids),
        db.from("item_prices").select("item_id,item_unit_id,price").eq("company_id", companyId).eq("price_list_id", opts.defaultListId).in("item_id", ids),
      ]);
      if (units.error) readFailed("item_units", units.error);
      if (prices.error) readFailed("item_prices", prices.error);
      const baseUnit = new Map(page.map((r) => [r.id, r.base_unit_id]));
      const baseItemUnit = new Map<string, string>();
      for (const u of units.data ?? []) if (baseUnit.get(u.item_id) === u.unit_id) baseItemUnit.set(u.item_id, u.id);
      for (const p of prices.data ?? []) if (baseItemUnit.get(p.item_id) === p.item_unit_id) basePrice.set(p.item_id, plain(p.price) ?? "0");
    }

    const rows: ItemListRow[] = page.map((r) => ({
      id: r.id, code: r.code, nameAr: r.name_ar, nameEn: r.name_en, kind: r.kind as ItemKind, categoryId: r.category_id,
      baseUnitId: r.base_unit_id, priceCurrency: r.price_currency as Currency, trackBatches: r.track_batches, isWeighed: r.is_weighed,
      isActive: r.is_active, minStock: plain(r.min_stock), basePrice: basePrice.get(r.id) ?? null,
    }));
    const last = page[page.length - 1];
    return { rows, next: all.length > opts.limit && last ? { name: last.name_ar, id: last.id } : null };
  },

  /** Average and last cost of the given items. ONLY for a member with inventory.cost.view (RLS refuses everyone else anyway). */
  async itemCosts(companyId: string, itemIds: string[]): Promise<Map<string, ItemCost>> {
    const out = new Map<string, ItemCost>();
    if (itemIds.length === 0) return out;
    const db = await createServerClient();
    const { data, error } = await db.from("item_costs").select("item_id,avg_cost_base,last_cost_base").eq("company_id", companyId).in("item_id", itemIds);
    if (error) readFailed("item_costs", error);
    for (const c of data ?? []) out.set(c.item_id, { avg: plain(c.avg_cost_base) ?? "0", last: plain(c.last_cost_base) });
    return out;
  },

  async getItem(companyId: string, id: string, costVisible: boolean): Promise<ItemDetail | null> {
    const db = await createServerClient();
    const { data: i, error } = await db.from("items")
      .select(`${ITEM_COLS},tax_id,scale_code,expiry_alert_days`).eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("items", error);
    if (!i) return null;
    const [units, barcodes, prices] = await Promise.all([
      db.from("item_units").select("id,unit_id,factor").eq("company_id", companyId).eq("item_id", id).order("factor"),
      db.from("item_barcodes").select("item_unit_id,barcode").eq("company_id", companyId).eq("item_id", id).order("barcode"),
      db.from("item_prices").select("price_list_id,item_unit_id,price").eq("company_id", companyId).eq("item_id", id),
    ]);
    if (units.error) readFailed("item_units", units.error);
    // a branch price is visible only to members who can reach its branch (RLS)
    const branchPrices = await db.from("branch_item_prices").select("branch_id,price_list_id,item_unit_id,price")
      .eq("company_id", companyId).in("item_unit_id", (units.data ?? []).map((u) => u.id));
    if (barcodes.error) readFailed("item_barcodes", barcodes.error);
    if (prices.error) readFailed("item_prices", prices.error);
    if (branchPrices.error) readFailed("branch_item_prices", branchPrices.error);
    const unitRows: ItemUnitDetail[] = (units.data ?? []).map((u) => ({
      itemUnitId: u.id, unitId: u.unit_id, factor: plain(u.factor) ?? "1",
      barcodes: (barcodes.data ?? []).filter((b) => b.item_unit_id === u.id).map((b) => b.barcode),
    }));
    const mine = new Set(unitRows.map((u) => u.itemUnitId));
    const priceRows: ItemPriceDetail[] = (prices.data ?? []).map((p) => ({ priceListId: p.price_list_id, itemUnitId: p.item_unit_id, price: plain(p.price) ?? "0" }));
    const branchRows: BranchPriceDetail[] = (branchPrices.data ?? []).filter((p) => mine.has(p.item_unit_id))
      .map((p) => ({ branchId: p.branch_id, priceListId: p.price_list_id, itemUnitId: p.item_unit_id, price: plain(p.price) ?? "0" }));
    const detail: ItemDetail = {
      id: i.id, code: i.code, nameAr: i.name_ar, nameEn: i.name_en, categoryId: i.category_id, kind: i.kind as ItemKind, baseUnitId: i.base_unit_id,
      priceCurrency: i.price_currency as Currency, taxId: i.tax_id, trackBatches: i.track_batches, isWeighed: i.is_weighed, scaleCode: i.scale_code,
      expiryAlertDays: i.expiry_alert_days, minStock: plain(i.min_stock), isActive: i.is_active, units: unitRows, prices: priceRows, branchPrices: branchRows,
    };
    if (costVisible) detail.cost = (await inventoryRepo.itemCosts(companyId, [id])).get(id) ?? null;
    return detail;
  },

  async itemByScaleCode(companyId: string, scaleCode: string): Promise<{ id: string; code: string } | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("items").select("id,code").eq("company_id", companyId).eq("scale_code", scaleCode).maybeSingle();
    if (error) readFailed("items", error);
    return data ? { id: data.id, code: data.code } : null;
  },

  /** The first active branch the caller can see (RLS), for lookups that need one. */
  async firstBranchId(companyId: string): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("branches").select("id").eq("company_id", companyId).eq("is_active", true).order("code").limit(1);
    if (error) readFailed("branches", error);
    return data?.[0]?.id ?? null;
  },

  /**
   * How many list prices item_prices_bulk_update would change: the prices of the list (restricted to the categories when given).
   * One embedded count; when PostgREST cannot resolve the embedding, the same number is counted item by item.
   */
  async countPricesInScope(companyId: string, priceListId: string, categoryIds: string[] | null): Promise<number> {
    const db = await createServerClient();
    if (!categoryIds) {
      const { count, error } = await db.from("item_prices").select("id", { count: "exact", head: true }).eq("company_id", companyId).eq("price_list_id", priceListId);
      if (error) readFailed("item_prices", error);
      return count ?? 0;
    }
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const loose = db as any;
    const embedded = await loose.from("item_prices").select("id, item_units!inner(items!inner(category_id))", { count: "exact", head: true })
      .eq("company_id", companyId).eq("price_list_id", priceListId).in("item_units.items.category_id", categoryIds);
    if (!embedded.error) return (embedded.count as number | null) ?? 0;

    const ids: string[] = [];
    for (let from = 0; ; from += 1000) {
      const { data, error } = await db.from("items").select("id").eq("company_id", companyId).in("category_id", categoryIds).order("id").range(from, from + 999);
      if (error) readFailed("items", error);
      ids.push(...(data ?? []).map((r) => r.id));
      if ((data ?? []).length < 1000) break;
    }
    let total = 0;
    for (let i = 0; i < ids.length; i += 100) {
      const { count, error } = await db.from("item_prices").select("id", { count: "exact", head: true })
        .eq("company_id", companyId).eq("price_list_id", priceListId).in("item_id", ids.slice(i, i + 100));
      if (error) readFailed("item_prices", error);
      total += count ?? 0;
    }
    return total;
  },
};

export type InventoryRepo = typeof inventoryRepo;
