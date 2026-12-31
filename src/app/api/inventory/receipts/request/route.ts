import type { NextRequest } from "next/server";
import { receiptRequestQuerySchema } from "@/features/inventory/schemas";
import { inventoryService, stockService } from "@/features/inventory/service";
import { actionResponse, PRIVATE_HEADERS } from "@/lib/actions/http";

// GET /api/inventory/receipts/request?company=<id>&invoice=<id>&request=<id>
// The note a receive request made, or that it made none (T013, P2-20): asked by the form that never had the answer. A read and not a server action: those wait for each
// other, and a slow question would hold back the press that sends the request again. No quantity, no price.
export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const parsed = receiptRequestQuerySchema.safeParse({ company: sp.get("company") ?? "", invoice: sp.get("invoice") ?? "", request: sp.get("request") ?? "" });
  if (!parsed.success) return Response.json({ ok: false, code: "VALIDATION_FAILED" }, { status: 400, headers: PRIVATE_HEADERS });
  if (!(await inventoryService.currentUserId())) return Response.json({ ok: false, code: "NOT_AUTHENTICATED" }, { status: 401, headers: PRIVATE_HEADERS });
  try {
    return actionResponse(await stockService.receiptUnder(parsed.data.company, parsed.data.invoice, parsed.data.request));
  } catch {
    return Response.json({ ok: false, code: "UNKNOWN" }, { status: 500, headers: PRIVATE_HEADERS });
  }
}
