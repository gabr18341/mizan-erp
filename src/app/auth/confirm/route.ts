import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { platformService } from "@/features/platform/service";
import { confirmTarget, parseOtpType } from "@/lib/actions/auth-confirm";

// Emailed links (sign-up confirmation, password recovery, email change, invite) land here.
// GET with `token_hash`, `type` and `next`: the SERVER client verifies the hash so the session cookies are set.
// Success -> safeNext(next) (recovery always -> /reset-password); anything else -> /login?error=link_invalid.
// The token hash is never logged.
export async function GET(request: NextRequest) {
  const params = request.nextUrl.searchParams;
  const tokenHash = params.get("token_hash");
  const type = parseOtpType(params.get("type"));

  let target = "/login?error=link_invalid";
  if (tokenHash && type) {
    const res = await platformService.confirmEmail(tokenHash, type);
    if (res.ok) target = confirmTarget(type, params.get("next"));
  }

  const response = NextResponse.redirect(new URL(target, request.nextUrl.origin));
  // The response sets (or refuses) a session: never cacheable.
  response.headers.set("Cache-Control", "private, no-store");
  return response;
}
