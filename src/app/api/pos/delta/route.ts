import type { NextRequest } from "next/server";
import { actionResponse } from "@/lib/actions/http";
import { fail } from "@/lib/actions/result";
import { posDeltaQuerySchema } from "@/features/pos/schemas";
import { posService } from "@/features/pos/service";

// GET /api/pos/delta?company=<id>&terminal=<id>&since=<server_time of the last answer>
// What changed since the device's last refresh (TRD 04 §3). pos_delta authorizes.
export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const q = posDeltaQuerySchema.safeParse({ company: sp.get("company"), terminal: sp.get("terminal"), since: sp.get("since") });
  if (!q.success) return actionResponse(fail("VALIDATION_FAILED"));
  if (!(await posService.currentUserId())) return actionResponse(fail("NOT_AUTHENTICATED"));
  return actionResponse(await posService.delta(q.data.company, q.data.terminal, q.data.since));
}
