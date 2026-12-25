import type { NextRequest } from "next/server";
import { availableQuerySchema } from "@/features/inventory/schemas";
import { inventoryService } from "@/features/inventory/service";

// GET /api/inventory/available?company=<id>&items=<id,id>&warehouses=<id,id>
// What a sale may take of each item in each warehouse (T012): the balance less what is sold and not delivered, in the base unit. Quantities only, read under
// RLS (a warehouse of a branch the member does not see is left out). A hint beside the typed quantity: the post judges under its own locks.
const PRIVATE = { "Cache-Control": "private, no-store" };

export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const list = (k: string) => [...new Set((sp.get(k) ?? "").split(",").filter(Boolean))];
  const parsed = availableQuerySchema.safeParse({ company: sp.get("company") ?? "", items: list("items"), warehouses: list("warehouses") });
  if (!parsed.success) return Response.json({ ok: false, code: "VALIDATION_FAILED" }, { status: 400, headers: PRIVATE });
  if (!(await inventoryService.currentUserId())) return Response.json({ ok: false, code: "NOT_AUTHENTICATED" }, { status: 401, headers: PRIVATE });
  try {
    return Response.json({ ok: true, data: await inventoryService.available(parsed.data.company, parsed.data.items, parsed.data.warehouses), warnings: [] }, { headers: PRIVATE });
  } catch {
    return Response.json({ ok: false, code: "UNKNOWN" }, { status: 500, headers: PRIVATE });
  }
}
