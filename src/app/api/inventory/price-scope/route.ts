import type { NextRequest } from "next/server";
import { priceScopeSchema } from "@/features/inventory/schemas";
import { inventoryService } from "@/features/inventory/service";

// GET /api/inventory/price-scope?company=<id>&list=<price list id>[&category=<id>]
// How many prices a bulk percentage update would touch (read before the confirmation; RLS limits what is counted).
const PRIVATE = { "Cache-Control": "private, no-store" };

export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const parsed = priceScopeSchema.safeParse({
    companyId: sp.get("company") ?? "",
    priceListId: sp.get("list") ?? "",
    categoryId: sp.get("category") || undefined,
  });
  if (!parsed.success) return Response.json({ ok: false, code: "VALIDATION_FAILED" }, { status: 400, headers: PRIVATE });
  if (!(await inventoryService.currentUserId())) {
    return Response.json({ ok: false, code: "NOT_AUTHENTICATED" }, { status: 401, headers: PRIVATE });
  }
  const { companyId, priceListId, categoryId } = parsed.data;
  try {
    const count = await inventoryService.priceScopeCount(companyId, priceListId, categoryId);
    return Response.json({ ok: true, data: { count }, warnings: [] }, { headers: PRIVATE });
  } catch {
    return Response.json({ ok: false, code: "UNKNOWN" }, { status: 500, headers: PRIVATE });
  }
}
