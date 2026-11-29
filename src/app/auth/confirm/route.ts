import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { platformService } from "@/features/platform/service";
import { confirmTarget, normalizeNext, parseOtpType } from "@/lib/actions/auth-confirm";
import { RECOVERY_COOKIE, RECOVERY_COOKIE_PATH, RECOVERY_MAX_AGE_SECONDS } from "@/lib/actions/auth-recovery";

// Emailed links (sign-up confirmation, password recovery, email change, invite) point here.
//  - GET changes nothing: mail scanners that pre-open links must not spend the one-time token. It forwards to the
//    /auth/verify page, whose single button POSTs back here.
//  - POST verifies the token hash with the SERVER client (so the session cookies are set), after checking that the
//    request comes from this site. Success -> the normalized `next` (recovery -> /reset-password), 303.
//    Anything else -> /login?error=link_invalid. The token hash is never logged.
const INVALID = "/login?error=link_invalid";

const redirect = (url: URL | string, status: 303 | 307, origin: string) => {
  const res = NextResponse.redirect(new URL(url, origin), status);
  res.headers.set("Cache-Control", "private, no-store");
  res.headers.set("Referrer-Policy", "no-referrer"); // the URL may carry the token hash
  return res;
};

export async function GET(request: NextRequest) {
  const { searchParams, origin } = request.nextUrl;
  const tokenHash = searchParams.get("token_hash");
  const type = parseOtpType(searchParams.get("type"));
  if (!tokenHash || !type) return redirect(INVALID, 307, origin);
  const verify = new URLSearchParams({
    token_hash: tokenHash,
    type,
    next: type === "recovery" ? "/reset-password" : normalizeNext(searchParams.get("next"), origin),
  });
  return redirect(`/auth/verify?${verify.toString()}`, 307, origin);
}

/**
 * Same-origin check for the POST: the Origin header must match the host the visitor reached us on. When Origin is
 * absent (some browsers omit it) or "null", the unforgeable `Sec-Fetch-Site: same-origin` is accepted instead.
 */
function sameOrigin(request: NextRequest): boolean {
  const origin = request.headers.get("origin");
  if (!origin || origin === "null") return request.headers.get("sec-fetch-site") === "same-origin";
  const host = request.headers.get("x-forwarded-host") ?? request.headers.get("host") ?? request.nextUrl.host;
  try {
    return new URL(origin).host === host;
  } catch {
    return false;
  }
}

export async function POST(request: NextRequest) {
  const { origin } = request.nextUrl;
  if (!sameOrigin(request)) return redirect(INVALID, 303, origin);

  let form: FormData;
  try {
    form = await request.formData();
  } catch {
    return redirect(INVALID, 303, origin);
  }
  const field = (name: string) => {
    const v = form.get(name);
    return typeof v === "string" ? v : null;
  };
  const tokenHash = field("token_hash");
  const type = parseOtpType(field("type"));
  if (!tokenHash || !type) return redirect(INVALID, 303, origin);

  const res = await platformService.confirmEmail(tokenHash, type);
  const response = redirect(res.ok ? confirmTarget(type, field("next"), origin) : INVALID, 303, origin);
  // Recovery only: mark THIS session as the recovery session (value = its session_id) for the /reset-password gate.
  const sessionId = res.ok ? (res.data as { sessionId?: string | null } | null)?.sessionId : null;
  if (res.ok && type === "recovery" && sessionId) {
    response.cookies.set(RECOVERY_COOKIE, sessionId, {
      httpOnly: true,
      sameSite: "lax",
      secure: origin.startsWith("https:"),
      path: RECOVERY_COOKIE_PATH,
      maxAge: RECOVERY_MAX_AGE_SECONDS,
    });
  }
  return response;
}
