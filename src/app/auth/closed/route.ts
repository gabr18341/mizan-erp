import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { platformService } from "@/features/platform/service";
import { safeNext } from "@/lib/actions/safe-next";
import { CLOSED_COOKIE, closedLogin } from "@/lib/actions/closed-session";

// GET /auth/closed?next=<path> (T010)
// Where a device is sent whose session was closed somewhere else: what is left of it here is cleared, and the sign-in page says one sentence and brings him back.
// It asks the API first, with the session itself: one that is alive is left alone and goes on to `next`, so an address like this in somebody's page or message signs
// nobody out. Where Supabase Auth does not answer nobody knows, and nothing is cleared.
export async function GET(request: NextRequest) {
  const next = safeNext(request.nextUrl.searchParams.get("next"));
  const alive = (await platformService.sessionHere()) !== "over";
  if (!alive) await platformService.forgetSession();
  const res = NextResponse.redirect(new URL(alive ? next : closedLogin(next), request.nextUrl.origin), 303);
  if (alive) res.cookies.delete(CLOSED_COOKIE);
  res.headers.set("Cache-Control", "private, no-store");
  return res;
}
