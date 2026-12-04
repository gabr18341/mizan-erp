import type { NextRequest } from "next/server";
import { itemStockQuerySchema } from "@/features/inventory/schemas";
import { inventoryService, stockService } from "@/features/inventory/service";

// GET /api/inventory/item-stock?company=<id>&item=<id>&warehouse=<id>
// What a document line needs after an item is picked: whether it tracks batches, its base unit, and its batches with their quantity in
// that warehouse (base unit). Quantities only, read under RLS (the warehouse's branch must be visible); never cost.
const PRIVATE = { "Cache-Control": "private, no-store" };

export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const parsed = itemStockQuerySchema.safeParse({ company: sp.get("company") ?? "", item: sp.get("item") ?? "", warehouse: sp.get("warehouse") ?? "" });
  if (!parsed.success) return Response.json({ ok: false, code: "VALIDATION_FAILED" }, { status: 400, headers: PRIVATE });
  if (!(await inventoryService.currentUserId())) return Response.json({ ok: false, code: "NOT_AUTHENTICATED" }, { status: 401, headers: PRIVATE });
  const { company, item, warehouse } = parsed.data;
  let data;
  try {
    data = await stockService.itemStock(company, item, warehouse);
  } catch {
    return Response.json({ ok: false, code: "UNKNOWN" }, { status: 500, headers: PRIVATE });
  }
  if (!data) return Response.json({ ok: false, code: "NOT_FOUND" }, { status: 404, headers: PRIVATE });
  return Response.json({ ok: true, data, warnings: [] }, { headers: PRIVATE });
}
