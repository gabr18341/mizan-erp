import type { NextRequest } from "next/server";
import { itemCostQuerySchema } from "@/features/inventory/schemas";
import { inventoryService, stockService } from "@/features/inventory/service";

// GET /api/inventory/item-cost?company=<id>&item=<id>
// The average cost per BASE unit a receipt line starts from (side task SV), for a member who holds inventory.cost.view only: anyone else
// gets INSUFFICIENT_PERMISSION and no cost is read. null = the item has no known cost yet (the line then needs one typed).
const PRIVATE = { "Cache-Control": "private, no-store" };

export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const parsed = itemCostQuerySchema.safeParse({ company: sp.get("company") ?? "", item: sp.get("item") ?? "" });
  if (!parsed.success) return Response.json({ ok: false, code: "VALIDATION_FAILED" }, { status: 400, headers: PRIVATE });
  if (!(await inventoryService.currentUserId())) return Response.json({ ok: false, code: "NOT_AUTHENTICATED" }, { status: 401, headers: PRIVATE });
  try {
    const res = await stockService.itemAverageCost(parsed.data.company, parsed.data.item);
    return Response.json(res, { status: res.ok ? 200 : 403, headers: PRIVATE });
  } catch {
    return Response.json({ ok: false, code: "UNKNOWN" }, { status: 500, headers: PRIVATE });
  }
}
