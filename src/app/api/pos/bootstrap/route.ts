import type { NextRequest } from "next/server";
import { actionResponse } from "@/lib/actions/http";
import { fail } from "@/lib/actions/result";
import { posTerminalQuerySchema } from "@/features/pos/schemas";
import { posService } from "@/features/pos/service";

// GET /api/pos/bootstrap?company=<id>&terminal=<id>
// The device's full reference data (TRD 04 §3). pos_bootstrap authorizes (pos.use on the terminal's branch).
export async function GET(request: NextRequest) {
  const sp = request.nextUrl.searchParams;
  const q = posTerminalQuerySchema.safeParse({ company: sp.get("company"), terminal: sp.get("terminal") });
  if (!q.success) return actionResponse(fail("VALIDATION_FAILED"));
  const me = await posService.currentUserId();
  if (!me) return actionResponse(fail("NOT_AUTHENTICATED"));
  const res = await posService.bootstrap(q.data.company, q.data.terminal);
  // `me`: the signed-in user, so the device can start its cashier list on that member (the PIN still decides)
  return actionResponse(res.ok ? { ...res, data: { ...res.data, me } } : res);
}
