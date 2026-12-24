import { createHmac } from "node:crypto";
import { expect } from "@playwright/test";
import type { Page } from "@playwright/test";
import type { SupabaseClient } from "@supabase/supabase-js";

// T005 Task 13b: TOTP codes for the e2e specs (RFC 6238: HMAC-SHA1, 30-second steps, 6 digits; the defaults GoTrue uses), computed from
// the key the setup page shows. A code is never used twice: GoTrue may refuse a code it already accepted, so the next one waits for a
// new 30-second step when needed (at most one step).

function base32(secret: string): Buffer {
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
  let bits = "";
  for (const ch of secret.replace(/=+$/, "").toUpperCase()) {
    const v = alphabet.indexOf(ch);
    if (v < 0) throw new Error("not a base32 secret");
    bits += v.toString(2).padStart(5, "0");
  }
  const bytes: number[] = [];
  for (let i = 0; i + 8 <= bits.length; i += 8) bytes.push(parseInt(bits.slice(i, i + 8), 2));
  return Buffer.from(bytes);
}

export function totp(secret: string, step = Math.floor(Date.now() / 30_000)): string {
  const counter = Buffer.alloc(8);
  counter.writeBigUInt64BE(BigInt(step));
  const h = createHmac("sha1", base32(secret)).update(counter).digest();
  const o = h[h.length - 1] & 0x0f;
  const n = ((h[o] & 0x7f) << 24) | (h[o + 1] << 16) | (h[o + 2] << 8) | h[o + 3];
  return String(n % 1_000_000).padStart(6, "0");
}

const lastStep = new Map<string, number>();
/** A code of a step not used before for this key (waits for the next step when the current one was used); also not in the last 3 s of a step. */
export async function freshCode(secret: string): Promise<string> {
  for (;;) {
    const now = Date.now();
    const step = Math.floor(now / 30_000);
    const left = (step + 1) * 30_000 - now;
    if ((lastStep.get(secret) ?? -1) < step && left > 3_000) {
      lastStep.set(secret, step);
      return totp(secret, step);
    }
    await new Promise((r) => setTimeout(r, left + 200));
  }
}

/** On /two-step (setup): «ابدأ الإعداد», read the key, type its first code. Returns the key. */
export async function enrollOnPage(page: Page): Promise<string> {
  await page.getByRole("button", { name: "ابدأ الإعداد" }).click();
  const secret = (await page.getByTestId("totp-secret").textContent({ timeout: 20_000 }))?.trim() ?? "";
  expect(secret).toMatch(/^[A-Z2-7]+=*$/);
  await page.getByLabel("الرمز المكوّن من ستة أرقام").fill(await freshCode(secret));
  await page.getByRole("button", { name: "تحقّق", exact: true }).click();
  return secret;
}

/** An authenticator verified through supabase-js for the signed-in client; returns its key. */
export async function enrolled(db: SupabaseClient): Promise<string> {
  const made = await db.auth.mfa.enroll({ factorType: "totp", issuer: "Mizan", friendlyName: `Mizan ${Date.now()}` });
  if (made.error) throw new Error(`enroll: ${made.error.message}`);
  const v = await db.auth.mfa.challengeAndVerify({ factorId: made.data.id, code: await freshCode(made.data.totp.secret) });
  if (v.error) throw new Error(`challengeAndVerify: ${v.error.message}`);
  return made.data.totp.secret;
}

/** Where the authenticator's code is asked (/two-step, the invitation page): type a fresh code of the key and press the button. */
export async function challengeOnPage(page: Page, secret: string, button = "تحقّق"): Promise<void> {
  await expect(page.getByTestId("two-step-challenge")).toBeVisible({ timeout: 20_000 });
  await page.getByLabel("الرمز المكوّن من ستة أرقام").fill(await freshCode(secret));
  await page.getByRole("button", { name: button, exact: true }).click();
}

/** A supabase-js client (signed in with the password) brought to aal2 with the account's verified factor. */
export async function verifyClient(db: SupabaseClient, secret: string): Promise<void> {
  const { data, error } = await db.auth.mfa.listFactors();
  if (error) throw new Error(`listFactors: ${error.message}`);
  const factor = data.totp[0];
  if (!factor) throw new Error("no verified TOTP factor");
  const v = await db.auth.mfa.challengeAndVerify({ factorId: factor.id, code: await freshCode(secret) });
  if (v.error) throw new Error(`challengeAndVerify: ${v.error.message}`);
}
