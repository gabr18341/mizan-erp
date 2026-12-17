import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { Client } from "pg";
import { dbSkipReason, probeSupabase } from "./support";
import { enrollOnPage } from "./two-step";

// T005 Task 13b part B: the security headers are on the responses, and the key pages load with ZERO Content-Security-Policy violations.
// The full policy is report-only (src/lib/security-headers.ts): a violation blocks nothing but fires `securitypolicyviolation`, which
// this spec collects from the first script of every page. Zero here is what allows enforcing it later (docs/ops/security.md).
// Pages: login, sign-up, forgot-password (signed out); the dashboard, sales/new and the POS entry of a new company; the till itself over
// the design preview's sample data (/design/pos); /admin (a platform admin after the second step). NOT run locally by the implementer.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};

type Violation = { directive: string; blocked: string; source: string };
declare global {
  interface Window { __cspViolations?: Violation[] }
}

/** Collect every CSP violation of every page this Page opens (installed before any page script runs). */
async function watch(page: Page): Promise<() => Promise<Violation[]>> {
  await page.addInitScript(() => {
    window.__cspViolations = [];
    document.addEventListener("securitypolicyviolation", (e) => {
      window.__cspViolations!.push({ directive: e.effectiveDirective, blocked: e.blockedURI, source: `${e.sourceFile}:${e.lineNumber}` });
    });
  });
  return async () => page.evaluate(() => window.__cspViolations ?? []);
}

/** Open the page, let it settle, and expect no violation on it. */
async function clean(page: Page, read: () => Promise<Violation[]>, path: string, ready?: () => Promise<void>) {
  await page.goto(path);
  if (ready) await ready();
  await page.waitForLoadState("networkidle").catch(() => undefined);
  expect(await read(), `CSP violations on ${path}`).toEqual([]);
}

test("every response carries the security headers (HSTS, nosniff, frame and referrer rules, the report-only CSP)", async ({ request }) => {
  const res = await request.get("/login");
  const h = res.headers();
  expect(h["strict-transport-security"]).toMatch(/max-age=\d{8,}; includeSubDomains/);
  expect(h["x-content-type-options"]).toBe("nosniff");
  expect(h["x-frame-options"]).toBe("DENY");
  expect(h["referrer-policy"]).toBe("strict-origin-when-cross-origin");
  expect(h["permissions-policy"]).toBe("camera=(), microphone=(), geolocation=()");
  expect(h["content-security-policy"]).toBe("frame-ancestors 'none'");
  expect(h["content-security-policy-report-only"]).toMatch(/default-src 'self'.*object-src 'none'.*frame-ancestors 'none'/);
});

test("the auth pages and the till load with no CSP violation", async ({ page }) => {
  const read = await watch(page);
  for (const path of ["/login", "/signup", "/forgot-password"]) {
    await clean(page, read, path, () => expect(page.getByRole("button").first()).toBeVisible());
  }
  // the till's own screen over sample data (its service worker registration and IndexedDB included)
  await clean(page, read, "/design/pos", () => expect(page.locator("main").first()).toBeVisible());
});

test.describe("signed-in pages (database)", () => {
  let skipReason: string | null = "BLOCKER: Supabase was not probed";
  test.beforeAll(async () => {
    skipReason = dbSkipReason(await probeSupabase());
    if (!skipReason && !process.env.LOCAL_DB_URL) skipReason = "LOCAL_DB_URL is not set (the platform admin fixture needs the local stack)";
  });
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("dashboard, sales/new, the POS entry and /admin load with no CSP violation", async ({ page }) => {
    test.setTimeout(180_000);
    const read = await watch(page);
    const email = testEmail("csp");
    await page.goto("/signup");
    await page.getByLabel("البريد الإلكتروني").fill(email);
    await page.getByLabel("كلمة المرور").fill(PASSWORD);
    await page.getByRole("button", { name: "أنشئ الحساب" }).click();
    await page.waitForURL("**/onboarding", { timeout: 20_000 });
    await page.getByLabel("اسم الشركة").fill("بقالة السياسة");
    await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
    await page.getByRole("button", { name: "التالي" }).click();
    await page.getByRole("button", { name: "أنشئ الشركة" }).click();
    await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    const c = new URL(page.url()).pathname;

    await clean(page, read, c, () => expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible());
    await clean(page, read, `${c}/sales/new`, () => expect(page.locator("main").first()).toBeVisible());
    await clean(page, read, `${c}/pos`, () => expect(page.locator("main").first()).toBeVisible());

    // the same account made a platform admin: the setup page (QR as a data: image) and /admin
    const db = new Client({ connectionString: process.env.LOCAL_DB_URL });
    await db.connect();
    try {
      await db.query("insert into public.platform_admins (user_id) select id from auth.users where email = $1", [email]);
    } finally {
      await db.end();
    }
    await page.goto("/admin");
    await expect(page).toHaveURL(/\/two-step/, { timeout: 20_000 });
    await enrollOnPage(page);
    await expect(page).toHaveURL(/\/admin$/, { timeout: 20_000 });
    await clean(page, read, "/admin", () => expect(page.getByRole("heading", { name: "الشركات والاشتراكات" })).toBeVisible());
  });
});
