import { actionResponse } from "@/lib/actions/http";
import { fail, ok } from "@/lib/actions/result";
import { posService } from "@/features/pos/service";

// GET /api/pos/session
// Is the device's session still signed in? The till asks after an upload failed in a way that may be an expired session: the proxy
// sends a signed-out server-action POST to /login, which the device cannot tell from a new build. No data (fix wave 3 round 1).
// T010: a session closed elsewhere is no session, though its token still reads well here: the API is asked.
export async function GET() {
  const me = await posService.currentUserId();
  return actionResponse(me && !(await posService.sessionClosed()) ? ok({ signed_in: true }) : fail("NOT_AUTHENTICATED"));
}
