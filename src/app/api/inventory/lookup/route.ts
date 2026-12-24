import type { NextRequest } from "next/server";
import { lookupQuerySchema } from "@/features/inventory/schemas";
import { inventoryService } from "@/features/inventory/service";

// GET /api/inventory/lookup?company=<id>&q=<name | code | barcode | scale label>[&branch=<id>][&list=<id>][&use=sale|purchase]
// Backed by item_lookup (and scale_barcode_parse for a 13-digit scale label). The RPC authorizes and scopes the branch; it never
// returns cost, so neither does this handler. Reusable by any screen that needs to find an item (the POS and documents later).
const PRIVATE = { "Cache-Control": "private, no-store" };

export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const parsed = lookupQuerySchema.safeParse({
    company: sp.get("company") ?? "",
    q: sp.get("q") ?? "",
    branch: sp.get("branch") || undefined,
    list: sp.get("list") || undefined,
    use: sp.get("use") || undefined,
  });
  if (!parsed.success) return Response.json({ ok: false, code: "VALIDATION_FAILED" }, { status: 400, headers: PRIVATE });
  if (!(await inventoryService.currentUserId())) {
    return Response.json({ ok: false, code: "NOT_AUTHENTICATED" }, { status: 401, headers: PRIVATE });
  }
  const { company, q, branch, list, use } = parsed.data;
  const res = await inventoryService.lookup(company, q, { branchId: branch, listId: list, use });
  if (res.ok) return Response.json(res, { headers: PRIVATE });
  const status = res.code === "INSUFFICIENT_PERMISSION" || res.code === "NOT_A_MEMBER" || res.code === "BRANCH_OUT_OF_SCOPE" ? 403 : res.code === "RATE_LIMITED" ? 429 : 400;
  return Response.json(res, { status, headers: PRIVATE });
}
