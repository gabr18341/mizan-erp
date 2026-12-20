import type { NextRequest } from "next/server";
import { alertsService } from "@/features/alerts/service";
import { UUID, refuse, refuseResult } from "@/lib/export/route";

// GET /api/alerts/counts?company=<id>[&branch=<id>]: the bell's counts (alerts_counts). A GET, not a Server Action: Next runs a client's
// Server Actions one at a time, so a save pressed while the bell's read was in flight would wait behind it (seconds on a large company).
// Gated as the action was: a valid company id, a session, then the RPC (it authorizes the member and scopes every count). The branch only
// narrows. The answer is {ok:true,data:{…}} or a refusal {ok:false,code}; it is never cached.
export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const companyId = sp.get("company") ?? "";
  const branch = sp.get("branch");
  if (!UUID.test(companyId) || (branch !== null && !UUID.test(branch))) return refuse(400, "VALIDATION_FAILED");
  if (!(await alertsService.currentUserId())) return refuse(401, "NOT_AUTHENTICATED");
  const res = await alertsService.counts(companyId, branch);
  if (!res.ok) return refuseResult(res);
  return Response.json(res, { headers: { "Cache-Control": "private, no-store" } });
}
