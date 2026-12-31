import { getCourse } from "@/i18n/course";
import { hasLocale } from "@/i18n/dictionaries";
import { clean, problems } from "@/lib/course";
import { confirmByMail, mailReady } from "@/lib/course-mail";
import { dbReady, mailAllowed, saveRegistration, visitorAllowed } from "@/lib/course-db";

/** Beside the database (eu-west-1). */
export const preferredRegion = "dub1";
export const maxDuration = 30;

const MAX_BYTES = 16_384;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

const answer = (status: number, body: object) => Response.json(body, { status, headers: { "Cache-Control": "no-store" } });

/** Asks Cloudflare whether the token is a real visitor's, for this form. Any doubt is a no. */
async function human(token: unknown, ip: string | null) {
  const secret = process.env.TURNSTILE_SECRET_KEY;
  if (!secret) return process.env.NODE_ENV !== "production";
  if (typeof token !== "string" || !token || token.length > 2048) return false;
  try {
    const res = await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ secret, response: token, ...(ip && { remoteip: ip }) }),
      signal: AbortSignal.timeout(8_000),
    });
    const out = (await res.json()) as { success?: boolean; action?: string };
    return out.success === true && out.action === "course";
  } catch {
    return false;
  }
}

/** Reads the body, but never more than the form can fill. */
async function read(request: Request): Promise<unknown> {
  if (Number(request.headers.get("content-length") ?? 0) > MAX_BYTES) return null;
  const text = await request.text();
  if (new TextEncoder().encode(text).length > MAX_BYTES) return null;
  try { return JSON.parse(text); } catch { return null; }
}

export async function POST(request: Request) {
  // Only our own pages: a form on another site cannot send a visitor's browser here.
  const origin = request.headers.get("origin");
  let sameSite = false;
  try { sameSite = Boolean(origin) && new URL(origin!).host === request.headers.get("host"); } catch { /* not a URL */ }
  if (!sameSite) return answer(403, { error: "origin" });
  if (!request.headers.get("content-type")?.startsWith("application/json")) return answer(415, { error: "type" });
  if (!dbReady()) return answer(503, { error: "closed" });

  const body = (await read(request)) as { requestId?: unknown; lang?: unknown; token?: unknown; answers?: unknown } | null;
  if (!body || typeof body !== "object") return answer(400, { error: "body" });
  const { requestId, lang, token } = body;
  if (typeof requestId !== "string" || !UUID.test(requestId) || typeof lang !== "string" || !hasLocale(lang)) return answer(400, { error: "body" });

  const answers = clean(body.answers);
  const fields = problems(answers);
  if (Object.keys(fields).length) return answer(400, { error: "fields", fields });
  // Set by Vercel itself; a visitor cannot write it.
  const ip = request.headers.get("x-real-ip");
  if (!(await human(token, ip))) return answer(403, { error: "human" });
  // After the bot check, so that failed tries do not use up the share of a shared address.
  if (!(await visitorAllowed(ip))) return answer(429, { error: "busy" });

  const saved = await saveRegistration(requestId, lang, answers, getCourse(lang).consent);
  if (saved === "limited") return answer(429, { error: "limited" });
  if (saved === "busy") return answer(429, { error: "busy" });
  if (saved === "failed") return answer(503, { error: "failed" });
  // The sign-up is kept whatever happens to its e-mail; the page says «we sent it» only when it left.
  const mailed = saved === "saved" && mailReady() && (await mailAllowed()) && (await confirmByMail(requestId, lang, answers));
  return answer(200, { ok: true, mailed });
}
