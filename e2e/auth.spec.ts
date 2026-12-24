import { expect, test } from "@playwright/test";
import { dbSkipReason, probeSupabase, SUPABASE_URL } from "./support";

// Launch-readiness auth flows. Auth calls run in the BROWSER against Supabase, so the specs that must not touch a
// hosted project (it would email real people) stub the Supabase endpoint with page.route and need no database.
// Only "sign-up lands on onboarding" talks to a real stack, and it skips with a named reason where confirmation is on.

const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const authCall = (path: string) => (url: URL) => url.href.startsWith(`${SUPABASE_URL}/auth/v1/${path}`);

test.describe("no database needed", () => {
  test("/forgot-password shows one neutral message and calls recover with the /auth/confirm redirect", async ({ page, baseURL }) => {
    let recoverUrl = "";
    await page.route(authCall("recover"), (route) => {
      recoverUrl = route.request().url();
      return route.fulfill({ status: 200, contentType: "application/json", body: "{}" });
    });
    await page.goto("/forgot-password");
    await page.getByLabel("البريد الإلكتروني").fill(`nobody-${stamp()}@example.org`);
    await page.getByRole("button", { name: "أرسل الرابط" }).click();
    await expect(page.getByText("إذا كان لهذا البريد حساب")).toBeVisible();
    // The page never says whether the address exists, and the recovery link comes back through /auth/confirm.
    expect(new URL(recoverUrl).searchParams.get("redirect_to")).toBe(`${baseURL}/auth/confirm?type=recovery&next=%2Freset-password`);
  });

  test("a per-account email 429 on /forgot-password is still the neutral message; the per-IP 429 is an error", async ({ page }) => {
    const answer = (code: string) =>
      page.route(authCall("recover"), (route) =>
        route.fulfill({ status: 429, contentType: "application/json", body: JSON.stringify({ code: 429, error_code: code, msg: "limit" }) }),
      );
    await answer("over_email_send_rate_limit");
    await page.goto("/forgot-password");
    await page.getByLabel("البريد الإلكتروني").fill("someone@example.org");
    await page.getByRole("button", { name: "أرسل الرابط" }).click();
    await expect(page.getByText("إذا كان لهذا البريد حساب")).toBeVisible();
    await page.unroute(authCall("recover"));
    await answer("over_request_rate_limit");
    await page.goto("/forgot-password");
    await page.getByLabel("البريد الإلكتروني").fill("someone@example.org");
    await page.getByRole("button", { name: "أرسل الرابط" }).click();
    await expect(page.getByRole("alert").filter({ hasText: "محاولات كثيرة" })).toBeVisible();
  });

  test("/auth/confirm GET only shows the confirm page; a bogus token fails on the button and lands on /login with the message", async ({ page }) => {
    await page.goto("/auth/confirm?token_hash=bogus&type=signup&next=/onboarding");
    await expect(page).toHaveURL(/\/auth\/verify\?/);
    await expect(page.getByRole("heading", { name: "أكّد للمتابعة" })).toBeVisible();
    const confirm = page.getByRole("button", { name: "تأكيد" });
    expect((await confirm.boundingBox())!.height).toBeGreaterThanOrEqual(44);
    await confirm.click(); // a plain form POST (no client code), but the page itself streams behind Suspense, which needs the browser's inline scripts
    await expect(page).toHaveURL(/\/login\?error=link_invalid$/);
    await expect(page.getByRole("alert").filter({ hasText: "انتهت صلاحية هذا الرابط" })).toBeVisible();
    await expect(page.getByRole("link", { name: "استعد كلمة المرور" })).toHaveAttribute("href", "/forgot-password");
    await expect(page.getByRole("link", { name: "أعد إرسال رسالة التأكيد" }).first()).toBeVisible();
  });

  test("a cross-site POST to /auth/confirm is refused", async ({ request }) => {
    const res = await request.post("/auth/confirm", {
      form: { token_hash: "bogus", type: "signup" },
      headers: { origin: "https://evil.example" },
      maxRedirects: 0,
    });
    expect(res.status()).toBe(303);
    expect(res.headers()["location"]).toContain("/login?error=link_invalid");
  });

  test("/auth/confirm without token or with an unknown type never reaches Supabase and goes to /login", async ({ page }) => {
    for (const qs of ["", "?token_hash=x&type=sms", "?type=signup"]) {
      await page.goto(`/auth/confirm${qs}`);
      await expect(page).toHaveURL(/\/login\?error=link_invalid$/);
    }
  });

  test("/reset-password without a recovery session goes to /forgot-password", async ({ page }) => {
    await page.goto("/reset-password");
    await expect(page).toHaveURL(/\/forgot-password$/);
    await expect(page.getByRole("heading", { name: "استعد كلمة المرور" })).toBeVisible();
  });

  test("the new public pages open without a session", async ({ page }) => {
    for (const path of ["/forgot-password", "/check-email"]) {
      await page.goto(path);
      await expect(page).toHaveURL(new RegExp(path));
    }
  });

  test("confirmation on: sign-up goes to /check-email showing the address, and resend waits 60 seconds", async ({ page }) => {
    const email = `owner-${stamp()}@example.org`;
    // Supabase with confirmation ON answers sign-up with the user and NO session.
    await page.route(authCall("signup"), (route) =>
      route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ id: "00000000-0000-4000-8000-000000000001", aud: "authenticated", role: "", email, identities: [], app_metadata: {}, user_metadata: {}, created_at: new Date().toISOString() }),
      }),
    );
    let resends = 0;
    await page.route(authCall("resend"), (route) => {
      resends += 1;
      return route.fulfill({ status: 200, contentType: "application/json", body: "{}" });
    });
    await page.goto("/signup");
    await page.getByLabel("البريد الإلكتروني").fill(email);
    await page.getByLabel("كلمة المرور").fill("E2e-pass-12345");
    await page.getByRole("button", { name: "أنشئ الحساب" }).click();
    await expect(page).toHaveURL(/\/check-email$/); // nothing personal in the URL
    await expect(page.getByText(email)).toBeVisible();
    // The email was just sent: the resend button shows the countdown and is disabled.
    const wait = page.getByRole("button", { name: /أعد الإرسال بعد \d+ ثانية/ });
    await expect(wait).toBeVisible();
    await expect(wait).toBeDisabled();
    expect((await wait.boundingBox())!.height).toBeGreaterThanOrEqual(44);
    expect(resends).toBe(0);
    // A reload does not bypass the wait.
    await page.reload();
    await expect(page.getByRole("button", { name: /أعد الإرسال بعد \d+ ثانية/ })).toBeDisabled();
  });

  test("/check-email resend: after the wait the button works, then the countdown starts again", async ({ page }) => {
    const email = `late-${stamp()}@example.org`;
    await page.addInitScript(
      ([key, pendingKey, pending]) => {
        sessionStorage.setItem(key, String(Date.now() - 61_000));
        sessionStorage.setItem(pendingKey, pending);
      },
      [`mizan:resend:${email}`, "mizan:pending-confirmation", JSON.stringify({ email, next: "/" })],
    );
    let body: { type?: string; email?: string } = {};
    await page.route(authCall("resend"), (route) => {
      body = route.request().postDataJSON();
      return route.fulfill({ status: 200, contentType: "application/json", body: "{}" });
    });
    await page.goto("/check-email");
    const resend = page.getByRole("button", { name: "أعد إرسال الرسالة" });
    await expect(resend).toBeEnabled();
    await resend.click();
    await expect(page.getByText("أرسلناها مرة أخرى")).toBeVisible();
    await expect(page.getByRole("button", { name: /أعد الإرسال بعد \d+ ثانية/ })).toBeDisabled();
    expect(body).toMatchObject({ type: "signup", email });
  });

  test("/check-email without a pending address asks for it", async ({ page }) => {
    await page.goto("/check-email");
    await expect(page.getByLabel("البريد الإلكتروني")).toBeVisible();
  });

  test("a 429 from Supabase is shown clearly on sign-in", async ({ page }) => {
    await page.route(authCall("token"), (route) =>
      route.fulfill({ status: 429, contentType: "application/json", body: JSON.stringify({ code: 429, error_code: "over_request_rate_limit", msg: "rate limit" }) }),
    );
    await page.goto("/login");
    await page.getByLabel("البريد الإلكتروني").fill("a@example.com");
    await page.getByLabel("كلمة المرور").fill("whatever-123");
    await page.getByRole("button", { name: "ادخل" }).click();
    await expect(page.getByRole("alert").filter({ hasText: "محاولات كثيرة" })).toBeVisible();
  });

  test("security headers are on every route; invite links send no cross-site referrer", async ({ request }) => {
    for (const path of ["/", "/login", "/forgot-password"]) {
      const res = await request.get(path, { maxRedirects: 0 });
      const h = res.headers();
      expect(h["content-security-policy"], path).toBe("frame-ancestors 'none'");
      expect(h["x-frame-options"], path).toBe("DENY");
      expect(h["x-content-type-options"], path).toBe("nosniff");
      expect(h["referrer-policy"], path).toBe("strict-origin-when-cross-origin");
      expect(h["permissions-policy"], path).toBe("camera=(), microphone=(), geolocation=()");
    }
    const invite = await request.get("/invite", { maxRedirects: 0 });
    expect(invite.status()).toBe(200);
    expect(invite.headers()["referrer-policy"]).toBe("same-origin");
    expect(invite.headers()["x-frame-options"]).toBe("DENY");
  });

  test("an invitation link of the earlier shape moves its secret behind «#» at once, kept by no cache (T010)", async ({ request }) => {
    const token = "Zz9-_".repeat(9).slice(0, 43);
    const res = await request.get(`/invite/${token}`, { maxRedirects: 0 });
    expect(res.status()).toBe(307);
    expect(res.headers().location).toMatch(new RegExp(`^(http://localhost:\\d+)?/invite#t=${token}$`));
    expect(res.headers()["cache-control"]).toContain("no-store");
    expect(res.headers()["referrer-policy"]).toBe("no-referrer");
    expect(await res.text()).not.toContain(token);
    // a cut link leads to the page too, which says it is not right; none of it is repeated
    expect((await request.get("/invite/cut-link", { maxRedirects: 0 })).headers().location).toMatch(/\/invite#t=$/);
  });

  test("the invitation page without a link, with a cut one, and when the server does not answer: words and a way on, never a blank page (T010)", async ({ page }) => {
    await page.goto("/invite");
    await expect(page.getByRole("heading", { name: "افتح الدعوة من رابطها" })).toBeVisible();
    await page.goto("/invite#t=cut");
    await expect(page.getByRole("heading", { name: "الرابط غير صحيح" })).toBeVisible();
    await page.route("**/invite", (route) => (route.request().method() === "POST" ? route.abort() : route.continue()));
    await page.goto(`/invite#t=${"A".repeat(43)}`);
    await expect(page.getByRole("alert").filter({ hasText: "تعذّر الاتصال" })).toBeVisible();
    await expect(page.getByRole("button", { name: "أعد المحاولة" })).toBeVisible();
  });
});

test.describe("sign-up against a real stack (confirmation off)", () => {
  let skipReason: string | null = "BLOCKER: Supabase was not probed";
  test.beforeAll(async () => {
    skipReason = dbSkipReason(await probeSupabase());
  });
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("sign-up still lands on onboarding", async ({ page }) => {
    const [local, domain] = (process.env.E2E_EMAIL ?? "e2e@mizan.test").split("@");
    await page.goto("/signup");
    await page.getByLabel("البريد الإلكتروني").fill(`${local}+e2e-auth${stamp()}@${domain}`);
    await page.getByLabel("كلمة المرور").fill("E2e-pass-" + Date.now());
    await page.getByRole("button", { name: "أنشئ الحساب" }).click();
    await page.waitForURL("**/onboarding", { timeout: 20_000 });
    await expect(page.getByLabel("اسم الشركة")).toBeVisible();
  });
});
