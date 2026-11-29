import { createClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { dbSkipReason, probeSupabase, SUPABASE_URL } from "./support";

// Real emails, real GoTrue: the local stack (supabase start) captures auth mail in Mailpit (web + API on :54324).
// Runs only when E2E_MAILBOX_URL points at it (CI sets it); locally it skips with a reason. Nothing here can email a
// real person: the mailbox is the stack's own catcher and the addresses are @mizan.test.
//
// Proves end to end: the recovery link lands on the /auth/verify interstitial, its button POST passes the
// same-origin check in a real browser (Origin is not "null"), GoTrue's recovery session carries amr=recovery so
// /reset-password opens, and an ordinary session does not.

const MAILBOX = process.env.E2E_MAILBOX_URL?.replace(/\/$/, "");
const NO_MAILBOX = "SKIPPED: E2E_MAILBOX_URL is not set (the local stack's Mailpit, http://127.0.0.1:54324; CI sets it)";
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;

type Summary = { ID: string; Subject: string };

/** Polls Mailpit until a message to `to` exists; returns its HTML body. Search and message API of Mailpit v1. */
async function waitForMail(to: string, subjectPart: string): Promise<{ html: string; subject: string }> {
  for (let i = 0; i < 40; i++) {
    const res = await fetch(`${MAILBOX}/api/v1/search?query=${encodeURIComponent(`to:"${to}"`)}`);
    if (res.ok) {
      const { messages } = (await res.json()) as { messages?: Summary[] };
      const hit = messages?.find((m) => m.Subject.includes(subjectPart));
      if (hit) {
        const full = (await (await fetch(`${MAILBOX}/api/v1/message/${hit.ID}`)).json()) as { HTML: string };
        return { html: full.HTML, subject: hit.Subject };
      }
    }
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error(`no mail to ${to} with "${subjectPart}" in ${MAILBOX}`);
}

/** The first link of the mail body, decoded like a mail client would. */
const linkOf = (html: string) => html.match(/href="([^"]+)"/)![1].replace(/&amp;/g, "&");

async function signUpViaUi(page: Page, email: string, password: string) {
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(password);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 }); // confirmation is off locally: the session is immediate
}

test.describe("real mail from the local stack", () => {
  let skipReason: string | null = NO_MAILBOX;
  test.beforeAll(async () => {
    skipReason = MAILBOX ? dbSkipReason(await probeSupabase()) : NO_MAILBOX;
  });
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("password recovery: mail -> interstitial -> confirm -> /reset-password (amr=recovery) -> new password -> sign in", async ({ page, context }) => {
    const email = `mb-rec-${stamp()}@mizan.test`;
    const oldPassword = "Old-pass-" + stamp();
    const newPassword = "New-pass-" + stamp();
    await signUpViaUi(page, email, oldPassword);

    // An ordinary signed-in session is NOT a recovery session: the reset page refuses it.
    await page.goto("/reset-password");
    await expect(page).toHaveURL(/\/forgot-password$/);

    // Sign out (clear the session cookies), then ask for a recovery link like a forgetful user.
    await context.clearCookies();
    await page.goto("/forgot-password");
    await page.getByLabel("البريد الإلكتروني").fill(email);
    await page.getByRole("button", { name: "أرسل الرابط" }).click();
    await expect(page.getByText("إذا كان لهذا البريد حساب")).toBeVisible();

    const mail = await waitForMail(email, "استعد كلمة المرور");
    const link = new URL(linkOf(mail.html));
    expect(link.origin + link.pathname).toBe("http://localhost:3100/auth/confirm");
    expect(link.searchParams.get("type")).toBe("recovery");
    expect(link.searchParams.get("token_hash")).toBeTruthy();
    expect(link.searchParams.get("next")).toBe("/reset-password");

    // Opening the link only shows the interstitial (nothing is spent) ...
    await page.goto(link.href);
    await expect(page).toHaveURL(/\/auth\/verify\?/);
    await expect(page.getByRole("heading", { name: "أكّد للمتابعة" })).toBeVisible();
    // ... the button verifies it: the POST must carry a real Origin, so the same-origin check passes.
    await page.getByRole("button", { name: "تأكيد" }).click();
    await expect(page).toHaveURL(/\/reset-password$/);
    // Diagnostic: the reset page streams and may still redirect client-side if the recovery gate refuses.
    await page.waitForLoadState("networkidle");
    console.log("[mailbox] url after confirm:", page.url());
    {
      // Diagnostic: decode the session cookie's access token and print only its amr/aal claims (no token is logged).
      const parts = (await page.context().cookies())
        .filter((c) => /^sb-.*-auth-token(\.\d+)?$/.test(c.name))
        .sort((a, b) => a.name.localeCompare(b.name));
      console.log("[mailbox] auth cookies:", parts.map((c) => c.name).join(","));
      try {
        let raw = parts.map((c) => c.value).join("");
        if (raw.startsWith("base64-")) raw = Buffer.from(raw.slice(7), "base64url").toString("utf8");
        const session = JSON.parse(raw) as { access_token?: string };
        const payload = JSON.parse(Buffer.from((session.access_token ?? "").split(".")[1] ?? "", "base64url").toString("utf8"));
        console.log("[mailbox] claims:", JSON.stringify({ amr: payload.amr, aal: payload.aal, iat: payload.iat, now: Math.floor(Date.now() / 1000) }));
      } catch (e) {
        console.log("[mailbox] could not decode session cookie:", (e as Error).message);
      }
    }
    await expect(page.getByRole("heading", { name: "اختر كلمة مرور جديدة" })).toBeVisible();

    await page.getByLabel("كلمة المرور الجديدة", { exact: true }).fill(newPassword);
    await page.getByLabel("أعد كتابة كلمة المرور الجديدة").fill(newPassword);
    await page.getByRole("button", { name: "احفظ كلمة المرور" }).click();
    await expect(page.getByText("تم تغيير كلمة المرور")).toBeVisible();
    await page.waitForURL("**/onboarding", { timeout: 20_000 });

    // The new password signs in; the old one no longer does.
    await context.clearCookies();
    await page.goto("/login");
    await page.getByLabel("البريد الإلكتروني").fill(email);
    await page.getByLabel("كلمة المرور").fill(oldPassword);
    await page.getByRole("button", { name: "ادخل" }).click();
    await expect(page.getByRole("alert").filter({ hasText: "غير صحيحة" })).toBeVisible();
    await page.getByLabel("كلمة المرور").fill(newPassword);
    await page.getByRole("button", { name: "ادخل" }).click();
    await page.waitForURL("**/onboarding", { timeout: 20_000 });

    // A used link does not work twice: the same mail link now ends on the invalid-link message.
    await context.clearCookies();
    await page.goto(link.href);
    await page.getByRole("button", { name: "تأكيد" }).click();
    await expect(page).toHaveURL(/\/login\?error=link_invalid$/);
  });

  test("templated mail: the email-change link has the documented shape and its confirm button is accepted", async ({ page }) => {
    // Sign-up confirmation mail cannot be triggered here (confirmation is off locally), so the email-change template
    // stands in for the real-mail check; the confirmation template's `next` handling is covered by
    // src/app/auth/confirm/__tests__/template-link.test.ts (rendered HTML fed to the route).
    const email = `mb-chg-${stamp()}@mizan.test`;
    const newEmail = `mb-chg-new-${stamp()}@mizan.test`;
    const client = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!, { auth: { persistSession: false } });
    const password = "Chg-pass-" + stamp();
    expect((await client.auth.signUp({ email, password })).error).toBeNull();
    expect((await client.auth.updateUser({ email: newEmail })).error).toBeNull();

    const mail = await waitForMail(newEmail, "أكّد تغيير بريدك");
    const link = new URL(linkOf(mail.html));
    expect(link.origin + link.pathname).toBe("http://localhost:3100/auth/confirm");
    expect(link.searchParams.get("type")).toBe("email_change");
    expect(link.searchParams.get("token_hash")).toBeTruthy();
    expect(link.searchParams.get("next")).toBe("/");

    await page.goto(link.href);
    await expect(page).toHaveURL(/\/auth\/verify\?/);
    await page.getByRole("button", { name: "تأكيد" }).click();
    // Accepted: whatever the double-confirmation state, it is not the invalid-link page.
    await page.waitForURL((u) => !u.pathname.startsWith("/auth/"), { timeout: 20_000 });
    expect(page.url()).not.toContain("link_invalid");
  });
});
