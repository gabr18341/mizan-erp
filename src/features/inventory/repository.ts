import "server-only";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import { leaveIfClosed, readFailed } from "@/lib/supabase/read-failed";
import { createServerClient } from "@/lib/supabase/server";
import { recordedAs, recordedUnder } from "@/lib/supabase/recorded";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult, Warning } from "@/lib/actions/result";
import type { DeliveryNote } from "@/types/delivery";
import type { ReceiptNote, RequestNote } from "@/types/receipt";
import type { Database, Json } from "@/types/database";
import type { ReportRpc } from "@/lib/inventory/reports";
import { isAbsent, ITEM_IMAGE_BUCKET, itemImageExtension } from "@/lib/inventory/item-image";
import type { ThumbAnswer } from "@/lib/inventory/item-image";
import type { ItemImageType } from "@/lib/inventory/item-image";
import { lateCountsFromRpc } from "@/lib/inventory/counts";
import { sumDecimal } from "@/lib/money/decimal-sum";
import type {
  BranchPriceDetail, CategoryRow, Currency, ItemCost, ItemCursor, ItemDetail, ItemFilters, ItemKind, ItemListRow, ItemOptional, ItemPriceDetail,
  ItemUnitDetail, ItemWarehouseBalance, PriceListRow, SupplierOption, TaxOption, UnitRow,
} from "@/types/inventory";
import type {
  AdjustmentDetail, AdjustmentReason, AdjustmentRow, AdjustmentStatus, ApproverOption, CountDetail, CountRow, CountScope, CountStatus, ItemRef, ItemStock, LateCount, Me,
  OpeningDetail, OpeningRow, Person, TransferDetail, TransferRow, TransferStatus, WarehouseOption,
} from "@/types/stock";

type Db = SupabaseClient<Database>;
type Rpc = { data: Json | null; error: PostgrestError | null; status?: number };

/**
 * Runs one RPC with the user's session client (RLS and in-RPC authorization apply). Warnings the RPC returns inside its payload
 * (`warnings: [{code, ...}]`, e.g. RATE_STALE) are lifted into the ActionResult.
 */
async function call(run: (db: Db) => PromiseLike<Rpc>, lost?: (e: PostgrestError, status?: number) => boolean): Promise<ActionResult<Json>> {
  const db = await createServerClient();
  const { data, error, status } = await run(db);
  if (error) {
    leaveIfClosed(error);
    const mapped = toActionError({ ...error, status });
    // Never log arguments or details: they can hold names and prices.
    if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
    return mapped.code === "UNKNOWN" && lost?.(error, status) ? fail("UNKNOWN", { reason: "network" }) : fail(mapped.code, mapped.detail);
  }
  const raw = (data as { warnings?: unknown } | null)?.warnings;
  const warnings: Warning[] = Array.isArray(raw)
    ? raw.filter((w): w is { code: string } => !!w && typeof (w as { code?: unknown }).code === "string").map((w) => ({ code: w.code, detail: w }))
    : [];
  return ok(data ?? null, warnings);
}

/**
 * No judgement of the database came back: a cut connection (status 0), a gateway's page (no code), or an API that lost the database. What was asked may have been
 * done. An error with the database's own code undid all of it. For the receipt note alone (T013): its form then sends the same request again.
 */
const noAnswer = (e: PostgrestError, status?: number): boolean => !status || !e.code || /^(PGRST00\d|08...|57P..|40003)$/.test(e.code);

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

const ITEM_COLS = "id,code,name_ar,name_en,kind,category_id,base_unit_id,price_currency,track_batches,is_weighed,is_active,min_stock,brand,is_sellable,is_purchasable,thumb_path";
/** T009: the rest of the optional fields (the item's page, the Excel export). */
const ITEM_MORE_COLS = "sale_unit_id,purchase_unit_id,min_sale_price,reorder_qty,preferred_supplier_id,description,hs_code,weight_kg,volume_m3,image_path";
type MoreRow = Pick<Database["public"]["Tables"]["items"]["Row"], "sale_unit_id" | "purchase_unit_id" | "is_sellable" | "is_purchasable" | "min_sale_price" | "reorder_qty"
  | "preferred_supplier_id" | "description" | "brand" | "hs_code" | "weight_kg" | "volume_m3" | "image_path" | "thumb_path">;
const moreOf = (i: MoreRow): ItemOptional => ({
  saleUnitId: i.sale_unit_id, purchaseUnitId: i.purchase_unit_id, isSellable: i.is_sellable, isPurchasable: i.is_purchasable, minSalePrice: plain(i.min_sale_price),
  reorderQty: plain(i.reorder_qty), preferredSupplierId: i.preferred_supplier_id, description: i.description, brand: i.brand, hsCode: i.hs_code, weightKg: plain(i.weight_kg),
  volumeM3: plain(i.volume_m3), imagePath: i.image_path, thumbPath: i.thumb_path,
});

/** One function per catalog RPC (TRD 03 §5) and per read, same name in camelCase. */
/** Ids per read of a list of items: a page of the items screen (50) is one group; the Excel export reads pages of 500 in groups of 50. */
const ITEM_IDS_PER_READ = 50;
function idGroups(ids: string[]): string[][] {
  const out: string[][] = [];
  for (let i = 0; i < ids.length; i += ITEM_IDS_PER_READ) out.push(ids.slice(i, i + ITEM_IDS_PER_READ));
  return out;
}

export const inventoryRepo = {
  recordedUnder,
  recordedAs,
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  // ------------------------------------------------------------------ RPCs
  itemUpsert: (companyId: string, item: Json) => call((db) => db.rpc("item_upsert", { p_company_id: companyId, p_item: item })),
  itemPricesBulkUpdate: (companyId: string, scope: Json, percent: number, requestId?: string) =>
    call((db) => db.rpc("item_prices_bulk_update", {
      p_company_id: companyId, p_scope: scope, p_percent: percent, ...(requestId ? { p_request_id: requestId } : {}),
    })),
  priceListUpsert: (companyId: string, priceList: Json) =>
    call((db) => db.rpc("price_list_upsert", { p_company_id: companyId, p_price_list: priceList })),
  branchPriceSet: (companyId: string, branchId: string, priceListId: string, itemUnitId: string, price: number | null) =>
    call((db) => db.rpc("branch_price_set", {
      p_company_id: companyId, p_branch_id: branchId, p_price_list_id: priceListId, p_item_unit_id: itemUnitId,
      p_price: price as number, // null deletes the branch price (the RPC accepts it; the generated type does not model nullable arguments)
    })),
  barcodeGenerate: (companyId: string, itemUnitId: string, requestId?: string) =>
    call((db) => db.rpc("barcode_generate_v2", { p_company_id: companyId, p_item_unit_id: itemUnitId, p_request_id: requestId })),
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
    const { data, error } = await db.from("units").select("id,name_ar,name_en,is_active,allows_fractions").eq("company_id", companyId).order("name_ar");
    if (error) readFailed("units", error);
    return (data ?? []).map((u) => ({ id: u.id, nameAr: u.name_ar, nameEn: u.name_en, isActive: u.is_active, allowsFractions: u.allows_fractions }));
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

  /** T009: the brands written so far on the company's items, each once whatever its case (suggestions, and the filter's choices). */
  async listBrands(companyId: string): Promise<string[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("items").select("brand").eq("company_id", companyId).not("brand", "is", null).order("updated_at", { ascending: false }).limit(1000);
    if (error) readFailed("item brands", error);
    const byKey = new Map<string, string>();
    for (const r of data ?? []) if (r.brand && !byKey.has(r.brand.toLowerCase())) byKey.set(r.brand.toLowerCase(), r.brand);
    return [...byKey.values()].sort((a, b) => a.localeCompare(b, "ar"));
  },

  /** T009: the suppliers an item may prefer. RLS gives none to a member who may not read the suppliers: the form then shows no such field. */
  async listSupplierOptions(companyId: string): Promise<SupplierOption[]> {
    const db = await createServerClient();
    const rows = await allPages((from, to) => db.from("suppliers").select("id,code,name,is_active").eq("company_id", companyId).order("name").order("id").range(from, to), "suppliers");
    return rows.map((s) => ({ id: s.id, code: s.code, name: s.name, isActive: s.is_active }));
  },

  /** T009: links to several images at once (one call to storage), good for an hour; what the member may not read, or is not there, has none. */
  async itemImageLinks(paths: string[]): Promise<Record<string, string>> {
    if (paths.length === 0) return {};
    const db = await createServerClient();
    const { data, error } = await db.storage.from(ITEM_IMAGE_BUCKET).createSignedUrls(paths, 3600);
    if (error) console.error("sign failed", { what: "item images" });
    return Object.fromEntries((data ?? []).flatMap((x) => (x.path && x.signedUrl && !x.error ? [[x.path, x.signedUrl]] : [])));
  },

  /** T009: one new object of an item (never replaced: upsert false); its path, or why storage refused it. */
  async uploadItemImage(companyId: string, itemId: string, file: File, type: ItemImageType): Promise<ActionResult<string>> {
    const db = await createServerClient();
    const path = `${companyId}/items/${itemId}/${crypto.randomUUID()}.${itemImageExtension(type)}`;
    const { error } = await db.storage.from(ITEM_IMAGE_BUCKET).upload(path, new File([file], "file", { type }), { upsert: false }); // the type of the File is what storage reads
    if (!error) return ok(path);
    const e = error as { message?: string; status?: number | string; statusCode?: number | string };
    const status = String(e.statusCode ?? e.status ?? "");
    if (status === "401" || status === "403" || /row-level security|unauthori[sz]ed|permission/i.test(e.message ?? "")) return fail("INSUFFICIENT_PERMISSION");
    if (status === "413" || status === "415" || /too large|exceeded the maximum|mime type/i.test(e.message ?? "")) return fail("VALIDATION_FAILED", { errors: [{ field: "image", code: "invalid" }] });
    console.error("upload failed", { what: "item image" });
    return fail("UNKNOWN");
  },

  /** T009: the bytes of a few thumbnails for the till (downloaded with the member's session, side by side). One that is not there is left out; one that could not be read now says so. */
  async itemThumbs(paths: string[]): Promise<ThumbAnswer[]> {
    const db = await createServerClient();
    const all = await Promise.all(paths.map(async (path): Promise<ThumbAnswer | null> => {
      try {
        const { data, error } = await db.storage.from(ITEM_IMAGE_BUCKET).download(path);
        if (data) return { path, base64: Buffer.from(await data.arrayBuffer()).toString("base64") };
        return isAbsent(error as { status?: number; statusCode?: string } | null) ? null : { path, failed: true };
      } catch {
        return { path, failed: true };
      }
    }));
    return all.filter((x) => x !== null);
  },

  /**
   * A page of items after `after` (keyset on name, id). Reads ONE extra row to know whether another page exists. Never reads cost.
   * `alongside` (T007 Task 6 fix 1) runs with the page's id and kind beside the base-price reads, so a read that only needs the ids (the
   * quantities on hand, the cost) does not wait for them; its answer comes back as `extra`.
   */
  async listItems<T = undefined>(
    companyId: string,
    opts: {
      filters: ItemFilters; categoryIds?: string[]; after?: ItemCursor | null; limit: number; defaultListId?: string | null;
      alongside?: (page: { id: string; kind: ItemKind }[]) => Promise<T>;
      /** T009: every optional field too (the Excel export) */
      more?: boolean;
    },
  ): Promise<{ rows: Omit<ItemListRow, "onHand">[]; next: ItemCursor | null; extra?: T }> {
    const db = await createServerClient();
    let q = db.from("items").select(ITEM_COLS).eq("company_id", companyId);
    if (opts.filters.brand) q = q.ilike("brand", opts.filters.brand.replace(/[\\%_]/g, "\\$&"));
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

    const extra = opts.alongside ? opts.alongside(page.map((r) => ({ id: r.id, kind: r.kind as ItemKind }))) : undefined;
    // awaited at the end (its failure fails the page); marked handled now so a failing price read first leaves no unhandled rejection
    extra?.catch(() => undefined);
    // the default list's price of each item's base unit
    const basePrice = new Map<string, string>();
    if (ids.length && opts.defaultListId) {
      // in groups of ITEM_IDS_PER_READ ids (a page of 50 is one group: unchanged), so a big page (the Excel export) keeps each address short
      // and each read under PostgREST's 1000 rows
      const groups = await Promise.all(idGroups(ids).map((group) => Promise.all([
        db.from("item_units").select("id,item_id,unit_id").eq("company_id", companyId).in("item_id", group),
        db.from("item_prices").select("item_id,item_unit_id,price").eq("company_id", companyId).eq("price_list_id", opts.defaultListId as string).in("item_id", group),
      ])));
      const baseUnit = new Map(page.map((r) => [r.id, r.base_unit_id]));
      const baseItemUnit = new Map<string, string>();
      for (const [units, prices] of groups) {
        if (units.error) readFailed("item_units", units.error);
        if (prices.error) readFailed("item_prices", prices.error);
        for (const u of units.data ?? []) if (baseUnit.get(u.item_id) === u.unit_id) baseItemUnit.set(u.item_id, u.id);
        for (const p of prices.data ?? []) if (baseItemUnit.get(p.item_id) === p.item_unit_id) basePrice.set(p.item_id, plain(p.price) ?? "0");
      }
    }

    const more = new Map<string, ItemOptional>();
    if (opts.more) {
      for (const { data: extraRows, error: moreError } of await Promise.all(idGroups(ids).map((group) =>
        db.from("items").select(`id,brand,is_sellable,is_purchasable,thumb_path,${ITEM_MORE_COLS}`).eq("company_id", companyId).in("id", group)))) {
        if (moreError) readFailed("items", moreError);
        for (const m of extraRows ?? []) more.set(m.id, moreOf(m));
      }
    }

    const rows: Omit<ItemListRow, "onHand">[] = page.map((r) => ({
      id: r.id, code: r.code, nameAr: r.name_ar, nameEn: r.name_en, kind: r.kind as ItemKind, categoryId: r.category_id,
      baseUnitId: r.base_unit_id, priceCurrency: r.price_currency as Currency, trackBatches: r.track_batches, isWeighed: r.is_weighed,
      isActive: r.is_active, minStock: plain(r.min_stock), basePrice: basePrice.get(r.id) ?? null,
      brand: r.brand, isSellable: r.is_sellable, isPurchasable: r.is_purchasable, thumbPath: r.thumb_path, ...(opts.more ? { more: more.get(r.id) } : {}),
    }));
    const last = page[page.length - 1];
    return { rows, next: all.length > opts.limit && last ? { name: last.name_ar, id: last.id } : null, ...(extra ? { extra: await extra } : {}) };
  },

  /** Average and last cost of the given items. ONLY for a member with inventory.cost.view (RLS refuses everyone else anyway). */
  async itemCosts(companyId: string, itemIds: string[]): Promise<Map<string, ItemCost>> {
    const out = new Map<string, ItemCost>();
    if (itemIds.length === 0) return out;
    const db = await createServerClient();
    const groups = await Promise.all(idGroups(itemIds).map((group) => db.from("item_costs").select("item_id,avg_cost_base,last_cost_base").eq("company_id", companyId).in("item_id", group)));
    for (const { data, error } of groups) {
      if (error) readFailed("item_costs", error);
      for (const c of data ?? []) out.set(c.item_id, { avg: plain(c.avg_cost_base) ?? "0", last: plain(c.last_cost_base) });
    }
    return out;
  },

  /**
   * T007 Task 6: the warehouses a stock figure covers. ONE scope with the inventory reports (R42, controller ruling of fix round 1):
   * `branchId` is the shell's current branch as the reports read it (currentBranchId / shellBranch().current): a chosen branch = the
   * normal warehouses of that branch; null = every normal warehouse the member can see (RLS: the warehouses of the member's branches),
   * the same set report_stock_balances reads for null. Inactive warehouses are kept (one that still holds stock is counted and marked);
   * the transit warehouse is never part of it (goods in transit are not on hand). Read with stockRepo.warehouses, under RLS.
   */
  async warehouseScope(companyId: string, branchId: string | null): Promise<WarehouseScope> {
    const all = await stockRepo.warehouses(companyId, true);
    return { branchId, warehouses: new Map(all.filter((w) => !branchId || w.branchId === branchId).map((w) => [w.id, w])) };
  },

  /**
   * T007 Task 6: the quantity on hand (base unit) of each given item in the scope's warehouses, summed over batches and warehouses.
   * stock_balances under RLS, by item id in batches of 200 (stock_balances_item_batch_idx), never unfiltered; zero rows are not read
   * (`qty <> 0`: they change no sum, and batch-tracked items keep them forever). A chosen branch's warehouses narrow the read too. Exact
   * decimal sums (decimal-sum, no float), negative kept (D2). An item without any balance row is absent from the map.
   */
  async onHand(companyId: string, itemIds: string[], scope: WarehouseScope): Promise<Map<string, string>> {
    const out = new Map<string, string>();
    const ids = [...new Set(itemIds)];
    if (ids.length === 0 || scope.warehouses.size === 0) return out;
    const db = await createServerClient();
    const whIds = [...scope.warehouses.keys()];
    const narrow = scope.branchId !== null && whIds.length <= 200;
    const batches: string[][] = [];
    for (let i = 0; i < ids.length; i += 200) batches.push(ids.slice(i, i + 200));
    const parts = await Promise.all(batches.map((batch) => allPages((from, to) => {
      let q = db.from("stock_balances").select("item_id,warehouse_id,qty").eq("company_id", companyId).in("item_id", batch).neq("qty", 0);
      if (narrow) q = q.in("warehouse_id", whIds);
      return q.order("id").range(from, to);
    }, "stock_balances")));
    const qty = new Map<string, string[]>();
    for (const rows of parts) for (const b of rows) {
      if (!scope.warehouses.has(b.warehouse_id)) continue;
      const list = qty.get(b.item_id) ?? [];
      list.push(plain(b.qty) ?? "0");
      qty.set(b.item_id, list);
    }
    for (const [itemId, values] of qty) {
      const sum = sumDecimal(values);
      if (sum === null) readFailed("stock_balances", { code: "qty_not_decimal" });
      out.set(itemId, sum);
    }
    return out;
  },

  /**
   * T012: what is sold and still to be delivered of each given item in each warehouse of the scope (stock_reserved under RLS, base unit): item id -> warehouse
   * id -> quantity. The available is the balance less this. Read as `onHand` reads the balances; nothing reserved = absent.
   */
  async reserved(companyId: string, itemIds: string[], scope: WarehouseScope): Promise<Map<string, Map<string, string>>> {
    const out = new Map<string, Map<string, string>>();
    const ids = [...new Set(itemIds)];
    if (ids.length === 0 || scope.warehouses.size === 0) return out;
    const db = await createServerClient();
    const batches = Array.from({ length: Math.ceil(ids.length / 200) }, (_, i) => ids.slice(i * 200, (i + 1) * 200));
    const parts = await Promise.all(batches.map((batch) => allPages((from, to) => db.from("stock_reserved").select("item_id,warehouse_id,qty").eq("company_id", companyId).in("item_id", batch)
      .gt("qty", 0).order("warehouse_id").order("item_id").range(from, to), "stock_reserved")));
    for (const rows of parts) for (const r of rows) {
      if (!scope.warehouses.has(r.warehouse_id)) continue;
      const of = out.get(r.item_id) ?? new Map<string, string>();
      of.set(r.warehouse_id, plain(r.qty) ?? "0");
      out.set(r.item_id, of);
    }
    return out;
  },

  /**
   * T007 Task 6: the item page's stock table in the scope's warehouses. The scope's warehouses and the item's balances (`qty <> 0`) are
   * read side by side, under RLS. Batches are added up per warehouse, a net zero is dropped, an inactive warehouse is kept (isActive
   * false: the page marks it). Ordered by warehouse code in code-unit order (collate "C"). Quantities only: no cost column anywhere.
   */
  async itemWarehouseBalances(companyId: string, itemId: string, branchId: string | null): Promise<ItemWarehouseBalance[]> {
    const db = await createServerClient();
    const place = inventoryRepo.warehouseScope(companyId, branchId);
    const [scope, held, rows] = await Promise.all([
      place, place.then((s) => inventoryRepo.reserved(companyId, [itemId], s)),
      allPages((from, to) => db.from("stock_balances").select("warehouse_id,qty").eq("company_id", companyId)
        .eq("item_id", itemId).neq("qty", 0).order("id").range(from, to), "stock_balances"),
    ]);
    const byWh = new Map<string, string[]>();
    for (const b of rows) if (scope.warehouses.has(b.warehouse_id)) byWh.set(b.warehouse_id, [...(byWh.get(b.warehouse_id) ?? []), plain(b.qty) ?? "0"]);
    const kept = held.get(itemId) ?? new Map<string, string>();
    // a warehouse with nothing in it and something sold from it (sold below zero) is a row too
    for (const w of kept.keys()) if (!byWh.has(w)) byWh.set(w, ["0"]);
    const out: ItemWarehouseBalance[] = [];
    for (const [w, values] of byWh) {
      const sum = sumDecimal(values);
      if (sum === null) readFailed("stock_balances", { code: "qty_not_decimal" });
      const reserved = kept.get(w) ?? "0";
      if (sum === "0" && reserved === "0") continue;
      const wh = scope.warehouses.get(w)!;
      out.push({ warehouseId: w, code: wh.code, nameAr: wh.nameAr, nameEn: wh.nameEn, isActive: wh.isActive !== false, qty: sum, reserved });
    }
    return out.sort((x, y) => (x.code < y.code ? -1 : x.code > y.code ? 1 : 0));
  },

  async getItem(companyId: string, id: string, costVisible: boolean): Promise<ItemDetail | null> {
    const db = await createServerClient();
    const { data: i, error } = await db.from("items")
      .select(`${ITEM_COLS},${ITEM_MORE_COLS},tax_id,scale_code,expiry_alert_days`).eq("company_id", companyId).eq("id", id).maybeSingle();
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
      expiryAlertDays: i.expiry_alert_days, minStock: plain(i.min_stock), isActive: i.is_active, units: unitRows, prices: priceRows, branchPrices: branchRows, more: moreOf(i),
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
    const embedded = await loose.from("item_prices").select("id, item_units!inner(items!item_units_company_id_item_id_fkey!inner(category_id))", { count: "exact", head: true })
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

/** The warehouses a stock figure covers (T007 Task 6): the shell's chosen branch, or null for every warehouse the member can see. */
export type WarehouseScope = { branchId: string | null; warehouses: Map<string, WarehouseOption> };

// ====================================================================== stock documents (T003 Task 9b)
// RPCs of TRD 03 §5.3-5.6 with their exact argument names, and the reads of the document screens. Nothing here reads a cost table
// (stock_transfer_line_costs, stock_adjustment_line_costs, stock_move_costs, item_costs): a document screen shows quantities only, so
// cost cannot reach any member's page, action or route response through it.

/** The most rows allPages returns. Documents hold up to 2000 lines; a read that would go past this fails instead of returning part. */
export const ALL_PAGES_CAP = 10_000;

/**
 * Reads `table` in pages of 1000 (PostgREST's max_rows) until a short page. Past ALL_PAGES_CAP rows it FAILS through readFailed
 * (T007 Task 6 fix 1): a partial answer would be a wrong total or a document with lines missing, never a safe one. Reaching exactly the
 * cap costs one more (empty) page read to tell "complete" from "cut".
 */
async function allPages<T>(page: (from: number, to: number) => PromiseLike<{ data: T[] | null; error: PostgrestError | null }>, what: string): Promise<T[]> {
  const out: T[] = [];
  for (let from = 0; ; from += 1000) {
    const { data, error } = await page(from, from + 999);
    if (error) readFailed(what, error);
    const rows = data ?? [];
    if (from >= ALL_PAGES_CAP) {
      if (rows.length > 0) readFailed(what, { code: "row_cap" });
      break;
    }
    out.push(...rows);
    if (rows.length < 1000) break;
  }
  return out;
}

const s = (v: unknown): string => (v === null || v === undefined ? "" : String(v));

export const stockRepo = {
  recordedUnder,
  recordedAs,
  // ------------------------------------------------------------------ RPCs
  // T012: deliveries
  deliveryNotePost: (companyId: string, note: Json) => call((db) => db.rpc("delivery_note_post", { p_company_id: companyId, p_note: note })),
  deliveryNoteReverse: (companyId: string, noteId: string, reason: string, requestId: string) =>
    call((db) => db.rpc("delivery_note_reverse", { p_company_id: companyId, p_note_id: noteId, p_reason: reason, p_request_id: requestId })),
  deliveryLoad: (companyId: string, invoiceId: string) => call((db) => db.rpc("delivery_load", { p_company_id: companyId, p_invoice_id: invoiceId })),
  undelivered: (companyId: string, filters: Json) => call((db) => db.rpc("report_undelivered_sales", { p_company_id: companyId, p_filters: filters })),
  /** Delivery notes under RLS (who delivers in the branch, or reads its invoices): one by its id, or those of an invoice, the newest first. */
  async deliveryNotes(companyId: string, by: { id: string } | { invoiceId: string }): Promise<DeliveryNote[]> {
    const db = await createServerClient();
    const read = db.from("delivery_notes").select("id,number,kind,status,invoice_id,branch_id,warehouse_id,note_date,receiver_name,notes,created_by,reverse_date,reverse_reason,reversed_by,warehouses(name_ar,name_en)")
      .eq("company_id", companyId);
    const { data, error } = await ("id" in by ? read.eq("id", by.id) : read.eq("invoice_id", by.invoiceId)).order("number", { ascending: false }).limit(200);
    if (error) readFailed("delivery notes", error);
    return (data ?? []).map((n) => {
      const w = n.warehouses as { name_ar: string; name_en: string | null } | null;
      return { id: n.id, number: n.number, kind: n.kind === "later" ? "later" : "immediate", status: n.status === "reversed" ? "reversed" : "posted", invoiceId: n.invoice_id, branchId: n.branch_id,
        warehouseId: n.warehouse_id, warehouse: { nameAr: w?.name_ar ?? "", nameEn: w?.name_en ?? null }, noteDate: n.note_date, receiverName: n.receiver_name, notes: n.notes, createdBy: n.created_by,
        reverseDate: n.reverse_date, reverseReason: n.reverse_reason, reversedBy: n.reversed_by };
    });
  },

  // T013: receipts of purchases
  receiptNotePost: (companyId: string, note: Json) => call((db) => db.rpc("receipt_note_post", { p_company_id: companyId, p_note: note }), noAnswer),
  receiptNoteReverse: (companyId: string, noteId: string, reason: string, requestId: string) =>
    call((db) => db.rpc("receipt_note_reverse", { p_company_id: companyId, p_note_id: noteId, p_reason: reason, p_request_id: requestId })),
  receiptLoad: (companyId: string, invoiceId: string) => call((db) => db.rpc("receipt_load", { p_company_id: companyId, p_invoice_id: invoiceId })),
  unreceived: (companyId: string, filters: Json) => call((db) => db.rpc("report_unreceived_purchases", { p_company_id: companyId, p_filters: filters })),
  /** The notes of a purchase this member may look into, each with the request that made it (null = a paper of the invoice itself), under RLS. */
  async receiptRequests(companyId: string, invoiceId: string): Promise<{ id: string; label: string; status: string; requestId: string | null }[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("receipt_notes").select("id,number,status,client_request_id").eq("company_id", companyId).eq("invoice_id", invoiceId);
    if (error) readFailed("receipt requests", error);
    return (data ?? []).map((n) => ({ id: n.id, label: n.number, status: n.status, requestId: n.client_request_id }));
  },
  /** What a note holds, line by line: names and quantities, under RLS. */
  async receiptGoods(companyId: string, noteId: string): Promise<RequestNote["goods"]> {
    const db = await createServerClient();
    const { data, error } = await db.from("receipt_note_lines").select("line_no,qty,items(name_ar,name_en),units(name_ar,name_en)").eq("company_id", companyId).eq("note_id", noteId).order("line_no").limit(200);
    if (error) readFailed("receipt goods", error);
    type Named = { name_ar: string; name_en: string | null } | null;
    return (data ?? []).map((l) => { const [i, u] = [l.items as Named, l.units as Named]; return { nameAr: i?.name_ar ?? "", nameEn: i?.name_en ?? null, qty: plain(l.qty) ?? "0", unitAr: u?.name_ar ?? "", unitEn: u?.name_en ?? null }; });
  },
  /** One receipt paper of a purchase under RLS: who receives goods in the branch, or reads its purchases (T013). */
  async receiptNote(companyId: string, id: string): Promise<ReceiptNote | null> {
    const db = await createServerClient();
    const { data: n, error } = await db.from("receipt_notes").select("id,number,kind,status,invoice_id,branch_id,warehouse_id,note_date,delivered_by,notes,reverse_date,reverse_reason,warehouses(name_ar,name_en)")
      .eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("receipt note", error);
    if (!n) return null;
    const w = n.warehouses as { name_ar: string; name_en: string | null } | null;
    return { id: n.id, number: n.number, kind: n.kind === "later" ? "later" : "immediate", status: n.status === "reversed" ? "reversed" : "posted", invoiceId: n.invoice_id, branchId: n.branch_id, warehouseId: n.warehouse_id,
      warehouse: { nameAr: w?.name_ar ?? "", nameEn: w?.name_en ?? null }, noteDate: n.note_date, deliveredBy: n.delivered_by, notes: n.notes, reverseDate: n.reverse_date, reverseReason: n.reverse_reason };
  },

  openingStockValidate: (companyId: string, rows: Json) => call((db) => db.rpc("opening_stock_validate", { p_company_id: companyId, p_rows: rows })),
  openingStockApply: (companyId: string, rows: Json) => call((db) => db.rpc("opening_stock_apply", { p_company_id: companyId, p_rows: rows })),
  openingStockUndo: (companyId: string, openingId: string, reason: string) =>
    call((db) => db.rpc("opening_stock_undo", { p_company_id: companyId, p_opening_id: openingId, p_reason: reason })),

  transferSaveDraft: (companyId: string, transfer: Json) => call((db) => db.rpc("stock_transfer_save_draft", { p_company_id: companyId, p_transfer: transfer })),
  transferSend: (companyId: string, transferId: string) => call((db) => db.rpc("stock_transfer_send", { p_company_id: companyId, p_transfer_id: transferId })),
  transferReceive: (companyId: string, transferId: string, lines: Json, approval: Json | null) =>
    call((db) => db.rpc("stock_transfer_receive", { p_company_id: companyId, p_transfer_id: transferId, p_lines: lines, ...(approval ? { p_approval: approval } : {}) })),
  transferCancel: (companyId: string, transferId: string, reason: string | null) =>
    call((db) => db.rpc("stock_transfer_cancel", { p_company_id: companyId, p_transfer_id: transferId, ...(reason ? { p_reason: reason } : {}) })),

  countStart: (companyId: string, warehouseId: string, scope: Json) =>
    call((db) => db.rpc("stock_count_start", { p_company_id: companyId, p_warehouse_id: warehouseId, p_scope: scope })),
  countRecord: (companyId: string, countId: string, lines: Json) => call((db) => db.rpc("stock_count_record", { p_company_id: companyId, p_count_id: countId, p_lines: lines })),
  countSubmit: (companyId: string, countId: string) => call((db) => db.rpc("stock_count_submit", { p_company_id: companyId, p_count_id: countId })),
  countPost: (companyId: string, countId: string) => call((db) => db.rpc("stock_count_post", { p_company_id: companyId, p_count_id: countId })),
  countCancel: (companyId: string, countId: string, reason: string | null) =>
    call((db) => db.rpc("stock_count_cancel", { p_company_id: companyId, p_count_id: countId, ...(reason ? { p_reason: reason } : {}) })),

  adjustmentSaveDraft: (companyId: string, adjustment: Json) => call((db) => db.rpc("stock_adjustment_save_draft", { p_company_id: companyId, p_adjustment: adjustment })),
  adjustmentCancel: (companyId: string, adjustmentId: string, reason: string | null) =>
    call((db) => db.rpc("stock_adjustment_cancel", { p_company_id: companyId, p_adjustment_id: adjustmentId, ...(reason ? { p_reason: reason } : {}) })),
  adjustmentPost: (companyId: string, adjustmentId: string, approval: Json, requestId: string) =>
    call((db) => db.rpc("stock_adjustment_post", { p_company_id: companyId, p_adjustment_id: adjustmentId, p_approval: approval, p_request_id: requestId })),
  adjustmentReverse: (companyId: string, adjustmentId: string, reason: string, approval: Json | null, requestId: string) =>
    call((db) => db.rpc("stock_adjustment_reverse", {
      p_company_id: companyId, p_adjustment_id: adjustmentId, p_reason: reason, p_request_id: requestId, ...(approval ? { p_approval: approval } : {}),
    })),

  /** A token bound to one document (TRD 03 §2.3). A wrong PIN is an ok answer {ok:false, code:'INVALID_APPROVER', locked_until?}. */
  approvalRequestV2: (companyId: string, approverMemberId: string, pin: string, permission: string, context: Json) =>
    call((db) => db.rpc("approval_request_v2", {
      p_company_id: companyId, p_approver_member_id: approverMemberId, p_pin: pin, p_permission: permission, p_context: context,
    })),

  // ------------------------------------------------------------------ reads (RLS decides what is visible)
  async me(companyId: string): Promise<Me | null> {
    const userId = await inventoryRepo.currentUserId();
    if (!userId) return null;
    const db = await createServerClient();
    const { data, error } = await db.from("company_members").select("id,role").eq("company_id", companyId).eq("user_id", userId).eq("status", "active").maybeSingle();
    if (error) readFailed("company_members", error);
    return data ? { userId, memberId: data.id, role: data.role } : null;
  },

  /** Active members with a user, by user id and by member id (a document's history names them). */
  async people(companyId: string): Promise<Person[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("company_members").select("id,user_id,invited_email,role").eq("company_id", companyId);
    if (error) readFailed("company_members", error);
    return (data ?? []).filter((m) => m.user_id).map((m) => ({ userId: m.user_id as string, memberId: m.id, email: m.invited_email, role: m.role }));
  },

  /**
   * Who may be asked to approve on `branchId`: active members whose role grants `permission` and who cover the branch (all branches or
   * a member_branches row). Role defaults only (company overrides are not readable by every member): a hint, the RPC decides.
   */
  async approvers(companyId: string, branchId: string, permission: string): Promise<ApproverOption[]> {
    const db = await createServerClient();
    const roles = await db.from("role_permissions").select("role_code").eq("permission", permission);
    if (roles.error) readFailed("role_permissions", roles.error);
    const codes = (roles.data ?? []).map((r) => r.role_code);
    if (codes.length === 0) return [];
    const [members, links] = await Promise.all([
      db.from("company_members").select("id,user_id,invited_email,role,all_branches").eq("company_id", companyId).eq("status", "active").in("role", codes),
      db.from("member_branches").select("member_id,branch_id").eq("company_id", companyId).eq("branch_id", branchId),
    ]);
    if (members.error) readFailed("company_members", members.error);
    if (links.error) readFailed("member_branches", links.error);
    const covered = new Set((links.data ?? []).map((l) => l.member_id));
    return (members.data ?? []).filter((m) => m.user_id && (m.all_branches || covered.has(m.id)))
      .map((m) => ({ memberId: m.id, email: m.invited_email, role: m.role }));
  },

  /** Normal (not transit) active warehouses of the branches the caller can see (RLS). Goods in transit are not a warehouse to pick. */
  async warehouses(companyId: string, includeInactive = false): Promise<WarehouseOption[]> {
    const db = await createServerClient();
    let q = db.from("warehouses").select("id,code,name_ar,name_en,address,branch_id,is_active,is_default_sales").eq("company_id", companyId).eq("kind", "normal");
    if (!includeInactive) q = q.eq("is_active", true);
    const { data, error } = await q.order("code");
    if (error) readFailed("warehouses", error);
    return (data ?? []).filter((w) => w.branch_id).map((w) => ({ id: w.id, code: w.code, nameAr: w.name_ar, nameEn: w.name_en, ...(w.address ? { address: w.address } : {}), branchId: w.branch_id as string, ...(w.is_default_sales ? { isDefaultSales: true as const } : {}), ...(includeInactive && w.is_active === false ? { isActive: false } : {}) }));
  },

  async itemRefs(companyId: string, ids: string[]): Promise<ItemRef[]> {
    if (ids.length === 0) return [];
    const db = await createServerClient();
    const out: ItemRef[] = [];
    for (let i = 0; i < ids.length; i += 200) {
      const { data, error } = await db.from("items").select("id,code,name_ar,name_en,base_unit_id,track_batches,is_weighed,weight_kg,volume_m3").eq("company_id", companyId).in("id", ids.slice(i, i + 200));
      if (error) readFailed("items", error);
      for (const r of data ?? []) out.push({ id: r.id, code: r.code, nameAr: r.name_ar, nameEn: r.name_en, baseUnitId: r.base_unit_id, trackBatches: r.track_batches, isWeighed: r.is_weighed,
        weightKg: r.weight_kg === null || r.weight_kg === undefined ? null : String(r.weight_kg), volumeM3: r.volume_m3 === null || r.volume_m3 === undefined ? null : String(r.volume_m3) });
    }
    return out;
  },

  async batchRefs(companyId: string, ids: string[]): Promise<{ id: string; batchNo: string; expiryDate: string | null }[]> {
    if (ids.length === 0) return [];
    const db = await createServerClient();
    const out: { id: string; batchNo: string; expiryDate: string | null }[] = [];
    for (let i = 0; i < ids.length; i += 200) {
      const { data, error } = await db.from("batches").select("id,batch_no,expiry_date").eq("company_id", companyId).in("id", ids.slice(i, i + 200));
      if (error) readFailed("batches", error);
      for (const b of data ?? []) out.push({ id: b.id, batchNo: b.batch_no, expiryDate: b.expiry_date });
    }
    return out;
  },

  /** An item's batches with their quantity in one warehouse (base unit), for a line's batch choice. Quantities only. */
  async itemStock(companyId: string, itemId: string, warehouseId: string): Promise<ItemStock | null> {
    const db = await createServerClient();
    const item = await db.from("items").select("id,base_unit_id,track_batches").eq("company_id", companyId).eq("id", itemId).maybeSingle();
    if (item.error) readFailed("items", item.error);
    if (!item.data) return null;
    if (!item.data.track_batches) return { itemId, trackBatches: false, baseUnitId: item.data.base_unit_id, batches: [] };
    const [batches, balances] = await Promise.all([
      db.from("batches").select("id,batch_no,expiry_date").eq("company_id", companyId).eq("item_id", itemId).order("expiry_date", { nullsFirst: false }).limit(200),
      db.from("stock_balances").select("batch_id,qty").eq("company_id", companyId).eq("item_id", itemId).eq("warehouse_id", warehouseId),
    ]);
    if (batches.error) readFailed("batches", batches.error);
    if (balances.error) readFailed("stock_balances", balances.error);
    const qty = new Map((balances.data ?? []).map((b) => [b.batch_id, plain(b.qty)]));
    return {
      itemId, trackBatches: true, baseUnitId: item.data.base_unit_id,
      batches: (batches.data ?? []).map((b) => ({ id: b.id, batchNo: b.batch_no, expiryDate: b.expiry_date, qty: qty.get(b.id) ?? null })),
    };
  },

  // ---------------------------------------------------------------- transfers
  /**
   * O21 (migration 12): every active normal warehouse of the company, names only, for the destination of a transfer (a member limited to
   * some branches cannot read the others' warehouses through RLS). Needs inventory.transfer.
   */
  transferDestinations: async (companyId: string): Promise<ActionResult<WarehouseOption[]>> => {
    const r = await call((db) => db.rpc("stock_transfer_destinations", { p_company_id: companyId }));
    if (!r.ok) return r;
    const raw = (r.data as { warehouses?: { id: string; code: string; name_ar: string; name_en: string | null; branch_id: string; branch_name: string; branch_name_en: string | null }[] } | null)?.warehouses ?? [];
    return ok(raw.map((w) => ({ id: w.id, code: w.code, nameAr: w.name_ar, nameEn: w.name_en, branchId: w.branch_id, branchName: w.branch_name, branchNameEn: w.branch_name_en })));
  },

  async transfers(companyId: string, opts: { sourceBranchIds?: string[]; destBranchIds?: string[]; /** from it or to it (once when both) */ eitherBranchId?: string | null; status?: TransferStatus[]; limit: number }): Promise<TransferRow[]> {
    const db = await createServerClient();
    let q = db.from("stock_transfers").select("id,number,status,source_warehouse_id,dest_warehouse_id,source_branch_id,dest_branch_id,created_at,sent_at,received_at,cancelled_at,doc_date,receive_date")
      .eq("company_id", companyId);
    // m-k: the branch SET a member covers (or the one chosen in the shell); none = every transfer RLS shows
    if (opts.sourceBranchIds) q = q.in("source_branch_id", opts.sourceBranchIds);
    if (opts.destBranchIds) q = q.in("dest_branch_id", opts.destBranchIds);
    if (opts.eitherBranchId) q = q.or(`source_branch_id.eq.${opts.eitherBranchId},dest_branch_id.eq.${opts.eitherBranchId}`);
    if (opts.status) q = q.in("status", opts.status);
    const { data, error } = await q.order("created_at", { ascending: false }).limit(opts.limit);
    if (error) readFailed("stock_transfers", error);
    return (data ?? []).map((t) => ({
      id: t.id, number: t.number, status: t.status as TransferStatus, sourceWarehouseId: t.source_warehouse_id, destWarehouseId: t.dest_warehouse_id,
      sourceBranchId: t.source_branch_id, destBranchId: t.dest_branch_id, createdAt: t.created_at, sentAt: t.sent_at, receivedAt: t.received_at, cancelledAt: t.cancelled_at,
      docDate: t.doc_date, receiveDate: t.receive_date,
    }));
  },

  /** companies.timezone (every member reads the company row under RLS): the zone of the company's calendar days. */
  async companyTimezone(companyId: string): Promise<string> {
    const db = await createServerClient();
    const { data, error } = await db.from("companies").select("timezone").eq("id", companyId).maybeSingle();
    if (error) readFailed("companies", error);
    if (!data?.timezone) throw new Error("the company's time zone could not be read");
    return data.timezone;
  },

  /** When a transfer last changed (a draft saved in another session moves it): send compares it with the page's (m-e). */
  async transferUpdatedAt(companyId: string, id: string): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("stock_transfers").select("updated_at").eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("stock_transfers", error);
    return data?.updated_at ?? null;
  },
  async transfer(companyId: string, id: string): Promise<TransferDetail | null> {
    const db = await createServerClient();
    const { data: t, error } = await db.from("stock_transfers").select("id,number,status,source_warehouse_id,dest_warehouse_id,source_branch_id,dest_branch_id,note,auto_receive,created_at,created_by,sent_at,sent_by,received_at,received_by,cancelled_at,cancelled_by,cancel_reason,shortage_approved_by,updated_at,doc_date,receive_date").eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("stock_transfers", error);
    if (!t) return null;
    const lines = await allPages((from, to) => db.from("stock_transfer_lines")
      .select("id,line_no,item_id,unit_id,factor,qty,base_qty,batch_id,note,qty_received,receive_note").eq("company_id", companyId).eq("transfer_id", id).order("line_no").range(from, to), "stock_transfer_lines");
    return {
      id: t.id, number: t.number, status: t.status as TransferStatus, sourceWarehouseId: t.source_warehouse_id, destWarehouseId: t.dest_warehouse_id,
      sourceBranchId: t.source_branch_id, destBranchId: t.dest_branch_id, createdAt: t.created_at, sentAt: t.sent_at, receivedAt: t.received_at,
      docDate: t.doc_date, receiveDate: t.receive_date,
      cancelledAt: t.cancelled_at, note: t.note, autoReceive: t.auto_receive, createdBy: t.created_by, sentBy: t.sent_by, receivedBy: t.received_by,
      cancelledBy: t.cancelled_by, cancelReason: t.cancel_reason, shortageApprovedBy: t.shortage_approved_by, updatedAt: t.updated_at,
      lines: lines.map((l) => ({
        id: l.id, lineNo: l.line_no, itemId: l.item_id, unitId: l.unit_id, factor: plain(l.factor) ?? "1", qty: plain(l.qty) ?? "0", baseQty: plain(l.base_qty) ?? "0",
        batchId: l.batch_id, note: l.note, qtyReceived: plain(l.qty_received), receiveNote: l.receive_note,
      })),
    };
  },

  // ---------------------------------------------------------------- counts
  async counts(companyId: string, opts: { branchId?: string; status?: CountStatus[]; limit: number }): Promise<CountRow[]> {
    const db = await createServerClient();
    let q = db.from("stock_counts").select("id,number,status,warehouse_id,branch_id,scope,started_at,posted_at,cancelled_at").eq("company_id", companyId);
    if (opts.branchId) q = q.eq("branch_id", opts.branchId);
    if (opts.status) q = q.in("status", opts.status);
    const { data, error } = await q.order("started_at", { ascending: false }).limit(opts.limit);
    if (error) readFailed("stock_counts", error);
    return (data ?? []).map((c) => ({
      id: c.id, number: c.number, status: c.status as CountStatus, warehouseId: c.warehouse_id, branchId: c.branch_id, scope: scopeOf(c.scope),
      startedAt: c.started_at, postedAt: c.posted_at, cancelledAt: c.cancelled_at,
    }));
  },

  /** A count and its lines. `withBook`: the book quantity is read only once the count waits for review (counters count blind). */
  async count(companyId: string, id: string): Promise<CountDetail | null> {
    const db = await createServerClient();
    const { data: c, error } = await db.from("stock_counts").select("id,number,status,warehouse_id,branch_id,scope,note,started_at,started_by,submitted_at,submitted_by,posted_at,posted_by,cancelled_at,cancelled_by,cancel_reason").eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("stock_counts", error);
    if (!c) return null;
    const withBook = c.status === "submitted" || c.status === "posted";
    const cols = withBook ? "id,line_no,item_id,batch_id,counted_qty,moves_after_qty,diff_qty,book_qty_at_start" : "id,line_no,item_id,batch_id,counted_qty,moves_after_qty,diff_qty";
    const lines = await allPages((from, to) => db.from("stock_count_lines").select(cols).eq("company_id", companyId).eq("count_id", id).order("line_no").range(from, to) as unknown as
      PromiseLike<{ data: Record<string, unknown>[] | null; error: PostgrestError | null }>, "stock_count_lines");
    return {
      id: c.id, number: c.number, status: c.status as CountStatus, warehouseId: c.warehouse_id, branchId: c.branch_id, scope: scopeOf(c.scope),
      startedAt: c.started_at, postedAt: c.posted_at, cancelledAt: c.cancelled_at, note: c.note, startedBy: c.started_by,
      submittedAt: c.submitted_at, submittedBy: c.submitted_by, postedBy: c.posted_by, cancelledBy: c.cancelled_by, cancelReason: c.cancel_reason,
      lines: lines.map((l) => ({
        id: s(l.id), lineNo: Number(l.line_no), itemId: s(l.item_id), batchId: (l.batch_id as string | null) ?? null,
        ...(withBook ? { bookQty: plain(l.book_qty_at_start as string) ?? "0" } : {}),
        countedQty: plain(l.counted_qty as string | null), movesAfterQty: plain(l.moves_after_qty as string | null), diffQty: plain(l.diff_qty as string | null),
      })),
    };
  },

  /** What the post will do and what to know before it (stock_count_review: the post's own figures; empty unless the count is submitted). */
  countReview: (companyId: string, countId: string) => call((db) => db.rpc("stock_count_review", { p_company_id: companyId, p_count_id: countId })),
  /** The posted counts that late till sales reached (stock_count_late_sales: the owner's, or the member's own). */
  async lateCounts(companyId: string): Promise<LateCount[]> {
    const r = await call((db) => db.rpc("stock_count_late_sales", { p_company_id: companyId }));
    if (!r.ok) readFailed("stock_count_late_sales", { code: r.code });
    return lateCountsFromRpc(r.data);
  },

  // ---------------------------------------------------------------- write-offs
  async adjustments(companyId: string, opts: { branchId?: string; status?: AdjustmentStatus[]; kind?: "write_off" | "reversal"; limit: number }): Promise<AdjustmentRow[]> {
    const db = await createServerClient();
    let q = db.from("stock_adjustments").select("id,number,kind,status,warehouse_id,branch_id,reason,created_at,posted_at,doc_date").eq("company_id", companyId);
    if (opts.branchId) q = q.eq("branch_id", opts.branchId);
    if (opts.status) q = q.in("status", opts.status);
    if (opts.kind) q = q.eq("kind", opts.kind);
    const { data, error } = await q.order("created_at", { ascending: false }).limit(opts.limit);
    if (error) readFailed("stock_adjustments", error);
    return (data ?? []).map((a) => ({
      id: a.id, number: a.number, kind: a.kind as AdjustmentRow["kind"], status: a.status as AdjustmentStatus, warehouseId: a.warehouse_id, branchId: a.branch_id,
      reason: a.reason as AdjustmentReason, createdAt: a.created_at, postedAt: a.posted_at, docDate: a.doc_date,
    }));
  },

  /** The document, its version and its lines in ONE read path (the version an approval is asked for comes with the lines shown). */
  async adjustment(companyId: string, id: string): Promise<AdjustmentDetail | null> {
    const db = await createServerClient();
    const { data: a, error } = await db.from("stock_adjustments")
      .select("id,number,kind,status,warehouse_id,branch_id,reason,note,version,makers,doc_date,created_at,created_by,updated_by,posted_at,posted_by,approved_by,self_approved,cancelled_at,cancelled_by,cancel_reason,reverses_id,reversed_by_id,stock_adjustment_lines(id,line_no,item_id,unit_id,factor,qty,base_qty,batch_id,reason,note)")
      .eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("stock_adjustments", error);
    if (!a) return null;
    const linked = [a.reverses_id, a.reversed_by_id].filter((x): x is string => !!x);
    const numbers = new Map<string, string>();
    const reversal = { at: null as string | null, by: null as string | null };
    if (linked.length) {
      const r = await db.from("stock_adjustments").select("id,number,posted_at,posted_by").eq("company_id", companyId).in("id", linked);
      if (r.error) readFailed("stock_adjustments", r.error);
      for (const x of r.data ?? []) {
        numbers.set(x.id, x.number);
        if (x.id === a.reversed_by_id) { reversal.at = x.posted_at; reversal.by = x.posted_by; }
      }
    }
    const lines = ((a as unknown as { stock_adjustment_lines: Record<string, unknown>[] }).stock_adjustment_lines ?? [])
      .map((l) => ({
        id: s(l.id), lineNo: Number(l.line_no), itemId: s(l.item_id), unitId: s(l.unit_id), factor: plain(l.factor as string) ?? "1", qty: plain(l.qty as string) ?? "0",
        baseQty: plain(l.base_qty as string) ?? "0", batchId: (l.batch_id as string | null) ?? null, reason: l.reason as AdjustmentReason, note: (l.note as string | null) ?? null,
      })).sort((x, y) => x.lineNo - y.lineNo);
    return {
      id: a.id, number: a.number, kind: a.kind as AdjustmentRow["kind"], status: a.status as AdjustmentStatus, warehouseId: a.warehouse_id, branchId: a.branch_id,
      reason: a.reason as AdjustmentReason, note: a.note, version: a.version, makers: a.makers ?? [], docDate: a.doc_date, createdAt: a.created_at, createdBy: a.created_by,
      updatedBy: a.updated_by, postedAt: a.posted_at, postedBy: a.posted_by, approvedBy: a.approved_by, selfApproved: a.self_approved,
      cancelledAt: a.cancelled_at, cancelledBy: a.cancelled_by, cancelReason: a.cancel_reason, reversesId: a.reverses_id, reversedById: a.reversed_by_id,
      reversesNumber: a.reverses_id ? numbers.get(a.reverses_id) ?? null : null, reversedByNumber: a.reversed_by_id ? numbers.get(a.reversed_by_id) ?? null : null,
      reversedAt: reversal.at, reversedBy: reversal.by,
      lines,
    };
  },

  /** The current version of a write-off (to tell "the draft changed" from "wrong token" after a refused post). */
  async adjustmentVersion(companyId: string, id: string): Promise<number | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("stock_adjustments").select("version").eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("stock_adjustments", error);
    return data?.version ?? null;
  },

  // ---------------------------------------------------------------- manual vouchers (side task SV): RPC reads, so a cost key is the RPC's to give
  voucherList: (companyId: string, filters: Json) => call((db) => db.rpc("stock_voucher_list", { p_company_id: companyId, p_filters: filters })),
  voucherGet: (companyId: string, id: string) => call((db) => db.rpc("stock_voucher_get", { p_company_id: companyId, p_voucher_id: id })),
  voucherSaveDraft: (companyId: string, voucher: Json) => call((db) => db.rpc("stock_voucher_save_draft", { p_company_id: companyId, p_voucher: voucher })),
  voucherPost: (companyId: string, id: string, requestId: string) =>
    call((db) => db.rpc("stock_voucher_post", { p_company_id: companyId, p_voucher_id: id, p_request_id: requestId })),
  voucherCancel: (companyId: string, id: string, reason: string | null) =>
    call((db) => db.rpc("stock_voucher_cancel", { p_company_id: companyId, p_voucher_id: id, ...(reason ? { p_reason: reason } : {}) })),
  /** T011: the stock slips; the RPC scopes the branches and gives a value only to a holder of inventory.cost.view. */
  slips: (companyId: string, filters: Json) => call((db) => db.rpc("report_stock_slips", { p_company_id: companyId, p_filters: filters })),
  voucherReasonList: (companyId: string, filters: Json) => call((db) => db.rpc("stock_voucher_reason_list", { p_company_id: companyId, p_filters: filters })),
  voucherReasonUpsert: (companyId: string, reason: Json) => call((db) => db.rpc("stock_voucher_reason_upsert", { p_company_id: companyId, p_reason: reason })),
  /** Whether the caller holds one permission (my_effective_permissions): the cost route asks before reading a cost table. */
  async hasPermission(companyId: string, permission: string): Promise<boolean> {
    const db = await createServerClient();
    const { data, error } = await db.rpc("my_effective_permissions", { p_company_id: companyId });
    if (error) readFailed("permissions", error);
    const keys = (data as { permissions?: unknown } | null)?.permissions;
    return Array.isArray(keys) && keys.includes(permission);
  },

  // ---------------------------------------------------------------- opening stock (RLS: inventory.opening AND inventory.cost.view, every branch)
  /** With a branch: the documents that hold a warehouse of it (one may hold several branches). */
  async openings(companyId: string, limit: number, branchId?: string | null): Promise<OpeningRow[]> {
    const db = await createServerClient();
    let q = db.from("stock_openings").select("id,status,entry_date,row_count,created_at,created_by,undone_at,undone_by,undone_reason,branch_ids")
      .eq("company_id", companyId);
    if (branchId) q = q.contains("branch_ids", [branchId]);
    const { data, error } = await q.order("created_at", { ascending: false }).limit(limit);
    if (error) readFailed("stock_openings", error);
    return (data ?? []).map(openingRow);
  },

  async opening(companyId: string, id: string): Promise<OpeningDetail | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("stock_openings").select("id,status,entry_date,row_count,created_at,created_by,undone_at,undone_by,undone_reason,branch_ids")
      .eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("stock_openings", error);
    if (!data) return null;
    const moves = await allPages((from, to) => db.from("stock_moves").select("id,warehouse_id,item_id,batch_id,qty")
      .eq("company_id", companyId).eq("source_type", "opening_stock").eq("source_id", id).eq("move_type", "opening").order("created_at").range(from, to), "stock_moves");
    return { ...openingRow(data), moves: moves.map((m) => ({ id: m.id, warehouseId: m.warehouse_id, itemId: m.item_id, batchId: m.batch_id, qty: plain(m.qty) ?? "0" })) };
  },
};

function openingRow(o: { id: string; status: string; entry_date: string; row_count: number; created_at: string; created_by: string | null; undone_at: string | null; undone_by: string | null; undone_reason: string | null; branch_ids: string[] }): OpeningRow {
  return {
    id: o.id, status: o.status as OpeningRow["status"], entryDate: o.entry_date, rowCount: o.row_count, createdAt: o.created_at, createdBy: o.created_by,
    undoneAt: o.undone_at, undoneBy: o.undone_by, undoneReason: o.undone_reason, branchIds: o.branch_ids,
  };
}

function scopeOf(raw: unknown): CountScope {
  const o = (raw ?? {}) as { kind?: string; category_id?: string; item_ids?: string[] };
  if (o.kind === "category" && o.category_id) return { kind: "category", categoryId: o.category_id };
  if (o.kind === "items" && Array.isArray(o.item_ids)) return { kind: "items", itemIds: o.item_ids };
  return { kind: "all" };
}

export type StockRepo = typeof stockRepo;

// ====================================================================== inventory reports (T003 Task 9c)
// The ten report RPCs of migration 11, one call each with (p_company_id, p_filters). The RPC authorizes, scopes the branches to the
// caller and drops the cost keys for a member without inventory.cost.view; the valuation is not called for him at all (service).
export const reportRepo = {
  run: (rpc: ReportRpc, companyId: string, filters: Json) => call((db) => db.rpc(rpc, { p_company_id: companyId, p_filters: filters })),

  /** The item of a code typed in a report filter (case-insensitive, exact): id and names, read under RLS. */
  async itemByCode(companyId: string, code: string): Promise<{ id: string; code: string; nameAr: string; nameEn: string | null } | null> {
    const db = await createServerClient();
    const pattern = code.replace(/[\\%_]/g, (c) => `\\${c}`);
    const { data, error } = await db.from("items").select("id,code,name_ar,name_en").eq("company_id", companyId).ilike("code", pattern).limit(2);
    if (error) readFailed("items", error);
    const hit = (data ?? []).find((i) => i.code.toLowerCase() === code.toLowerCase());
    return hit ? { id: hit.id, code: hit.code, nameAr: hit.name_ar, nameEn: hit.name_en } : null;
  },

  /** companies.settings.allow_negative_stock (absent = true, D2): every member reads the company row under RLS. */
  async negativeStockAllowed(companyId: string): Promise<boolean> {
    const db = await createServerClient();
    const { data, error } = await db.from("companies").select("settings").eq("id", companyId).maybeSingle();
    if (error) readFailed("companies", error);
    return (data?.settings as { allow_negative_stock?: unknown } | null)?.allow_negative_stock !== false;
  },
};
export type ReportRepo = typeof reportRepo;

// ====================================================================== inventory settings (T003 9c)
/** The permissions a company may override per role (role_override_set's whitelist, owner only). */
export const OVERRIDABLE_PERMISSIONS = ["inventory.cost.view", "inventory.items.manage", "inventory.prices.manage", "pos.price.override", "sales.discount.approve", "inventory.voucher.post", "inventory.delivery.post", "inventory.receipt.post"] as const;

export const settingsRepo = {
  /**
   * The roles, their default grant of each overridable permission, and the company's overrides. The overrides are readable only with
   * settings.manage (RLS): call this for such a member only (another member would read the defaults alone and be misled).
   */
  async permissionMatrix(companyId: string): Promise<{ roles: { code: string; nameAr: string; nameEn: string | null }[]; defaults: { role: string; permission: string }[]; overrides: { role: string; permission: string; granted: boolean }[] }> {
    const db = await createServerClient();
    const keys = [...OVERRIDABLE_PERMISSIONS];
    const [roles, defaults, overrides] = await Promise.all([
      db.from("roles").select("code,name_ar,name_en"),
      db.from("role_permissions").select("role_code,permission").in("permission", keys),
      db.from("company_role_overrides").select("role_code,permission,granted").eq("company_id", companyId).in("permission", keys),
    ]);
    if (roles.error) readFailed("roles", roles.error);
    if (defaults.error) readFailed("role_permissions", defaults.error);
    if (overrides.error) readFailed("company_role_overrides", overrides.error);
    return {
      roles: (roles.data ?? []).map((r) => ({ code: r.code, nameAr: r.name_ar, nameEn: r.name_en })),
      defaults: (defaults.data ?? []).map((d) => ({ role: d.role_code, permission: d.permission })),
      overrides: (overrides.data ?? []).map((o) => ({ role: o.role_code, permission: o.permission, granted: o.granted })),
    };
  },
  roleOverrideSet: (companyId: string, role: string, permission: string, granted: boolean) =>
    call((db) => db.rpc("role_override_set", { p_company_id: companyId, p_role: role, p_permission: permission, p_granted: granted })),
  /** companies.settings.allow_negative_stock through company_update_settings (validated key, owner only, audited by the companies trigger). */
  setNegativeStock: (companyId: string, allowed: boolean) =>
    call((db) => db.rpc("company_update_settings", { p_company_id: companyId, p_settings: { allow_negative_stock: allowed } })),
};
export type SettingsRepo = typeof settingsRepo;
