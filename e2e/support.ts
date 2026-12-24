// Shared by the DB-backed specs: is the Supabase project behind NEXT_PUBLIC_SUPABASE_URL usable for them?
//
// A hosted project with email confirmation ON (dev, prod) makes every sign-up send a real email and wait for it,
// so DB-backed specs skip there, with the reason named. CI runs them against the local stack (confirmation off) with
// E2E_REQUIRE_SUPABASE=1, where neither "unreachable" nor "confirmation on" is allowed to skip: both fail the run.

import type { Page } from "@playwright/test";

export const REQUIRE_SUPABASE = process.env.E2E_REQUIRE_SUPABASE === "1";
export const SUPABASE_URL = process.env.NEXT_PUBLIC_SUPABASE_URL ?? "https://uejknzetftaujpseeqew.supabase.co";

export type SupabaseProbe = { reachable: boolean; confirmationRequired: boolean };

/** Reads the public GET /auth/v1/settings (publishable key only): `mailer_autoconfirm: false` = confirmation required. */
export async function probeSupabase(): Promise<SupabaseProbe> {
  const headers = { apikey: process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "" };
  try {
    const health = await fetch(`${SUPABASE_URL}/auth/v1/health`, { headers, signal: AbortSignal.timeout(8000) });
    if (!health.ok) return { reachable: false, confirmationRequired: false };
    const settings = await fetch(`${SUPABASE_URL}/auth/v1/settings`, { headers, signal: AbortSignal.timeout(8000) });
    const body = settings.ok ? ((await settings.json()) as { mailer_autoconfirm?: boolean }) : {};
    // Unknown (settings unreadable) is treated as "confirmation required": the safe side, nothing gets emailed.
    return { reachable: true, confirmationRequired: body.mailer_autoconfirm !== true };
  } catch {
    return { reachable: false, confirmationRequired: false };
  }
}

/** Throws in CI mode when the stack is not what CI promises; otherwise returns the reason to skip, or null to run. */
export function dbSkipReason(p: SupabaseProbe): string | null {
  if (REQUIRE_SUPABASE) {
    if (!p.reachable) throw new Error(`E2E_REQUIRE_SUPABASE=1 but ${SUPABASE_URL} is not reachable (is \`supabase start\` running?)`);
    if (p.confirmationRequired) {
      throw new Error("E2E_REQUIRE_SUPABASE=1 but Supabase requires email confirmation; CI expects the local stack with confirmations off (supabase/config.toml)");
    }
    return null;
  }
  if (!p.reachable) return `BLOCKER: Supabase at ${SUPABASE_URL} is not reachable from this environment, so real auth cannot run`;
  if (p.confirmationRequired) {
    return `SKIPPED: ${new URL(SUPABASE_URL).host} requires email confirmation, so DB specs would send real emails. Run against the local stack (supabase start) or set E2E_REQUIRE_SUPABASE=1 with confirmation off`;
  }
  return null;
}

/** The newest e-mail of an address in the stack's mail catcher (Mailpit), once there are `n` of them for it. */
export async function newestMail(to: string, n = 1): Promise<string> {
  const mailbox = process.env.E2E_MAILBOX_URL?.replace(/\/$/, "");
  if (!mailbox) throw new Error("E2E_MAILBOX_URL is not set: the code of an invited person's e-mail cannot be read");
  for (let left = 60; left > 0; left--) {
    const { messages } = (await (await fetch(`${mailbox}/api/v1/search?query=${encodeURIComponent(`to:"${to}"`)}`)).json()) as { messages?: { ID: string }[] };
    if ((messages?.length ?? 0) >= n) return ((await (await fetch(`${mailbox}/api/v1/message/${messages![0].ID}`)).json()) as { HTML: string }).HTML;
    await new Promise((r) => setTimeout(r, 400));
  }
  throw new Error(`no e-mail number ${n} to an invited address within 24 seconds`);
}
/** The digits a code e-mail shows. */
export const codeIn = (html: string): string => />\s*(\d{6,10})\s*</.exec(html)?.[1] ?? "";

/**
 * T010: a person without an account joins from his invitation link, on its one page: the code of his mailbox, then a name and a password. The code is needed on the stack
 * of the shards too (e2e/invite.spec.ts runs with e-mail confirmation on). Ends on his way in.
 */
export async function joinByInvite(page: Page, link: string, password: string): Promise<void> {
  await page.goto(link);
  const email = await page.locator("header dd bdi[dir=ltr]").innerText();
  await page.getByRole("button", { name: "أرسل لي الرمز" }).click();
  await page.getByLabel("الرمز الذي في الرسالة").fill(codeIn(await newestMail(email)));
  await page.getByRole("button", { name: "أكّد وانضم" }).click();
  await page.getByLabel("اسمك").fill("عضو جديد");
  await page.getByLabel("كلمة المرور").fill(password);
  await page.getByRole("button", { name: "انضم", exact: true }).click();
}

/**
 * Reads a response body for a leak scan without ever rejecting (a rejection nobody awaits yet is an unhandled rejection and ends the test).
 * The browser drops the body of a response that a navigation cancelled ("Response body is not available for a response that was navigated
 * away from"). A GET is then fetched again through the same context (same cookies, same RSC / prefetch headers) and THAT body is returned,
 * so a cancelled prefetch is still scanned. A POST is never replayed: it could repeat a server action.
 *
 * `strict` decides what a body that stays unreadable means. It is true only where the response list is narrow (html / json / flight of
 * a page) and the test is the cost-leak check of the cashier (inventory.spec.ts, I1): there `unreadable` is true and the test fails, so
 * an unscanned body never passes as clean. The other capture helpers listen to EVERY non-static response (server-action POSTs, auth and
 * sync calls, polls) while specs reload, go offline or navigate hard right after an action; a body lost there is legitimate, so with
 * `strict` false `unreadable` is always false and the lost body is empty text (as before), while a readable replay is still scanned.
 */
export async function readBody(
  r: { text(): Promise<string>; url(): string; request(): { method(): string; headers(): Record<string, string> } },
  context: { request: { get(url: string, o?: { headers?: Record<string, string> }): Promise<{ ok(): boolean; text(): Promise<string> }> } },
  opts: { strict?: boolean } = {},
): Promise<{ url: string; text: string; unreadable: boolean }> {
  const url = r.url();
  const lost = { url, text: "", unreadable: opts.strict === true };
  try {
    return { url, text: await r.text(), unreadable: false };
  } catch {
    try {
      if (r.request().method() !== "GET") return lost;
      const skip = /^(?::|host$|cookie$|content-length$|connection$)/i;
      const headers = Object.fromEntries(Object.entries(r.request().headers()).filter(([k]) => !skip.test(k)));
      const again = await context.request.get(url, { headers });
      // an error page (401, 404, 500) is clean text but not the body that was sent: it must not stand in for it
      if (!again.ok()) return lost;
      return { url, text: await again.text(), unreadable: false };
    } catch {
      return lost;
    }
  }
}
