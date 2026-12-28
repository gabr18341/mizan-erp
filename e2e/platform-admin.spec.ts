import { randomUUID } from "node:crypto";
import { expect, test } from "@playwright/test";
import type { Browser, Locator, Page } from "@playwright/test";
import { Client } from "pg";
import { clickHydrated, hydrated } from "./hydration";
import { expectNotice, notices } from "./notice";
import { dbSkipReason, probeSupabase } from "./support";
import { enrollOnPage } from "./two-step";

// The platform panel (/admin), fix round 1 of PR #81. The first part runs on the sample page; the second against the stack, since what it is about is
// a company that LEAVES the list while its dialog is open: the dialog and what it says must stay until the person closes it.
const DAY = 86_400_000;
const shown = (d: Date) => new Intl.DateTimeFormat("en-GB", { timeZone: "Africa/Khartoum", day: "2-digit", month: "2-digit", year: "numeric" }).format(d);
const saidEnd = async (dialog: Locator) => (await dialog.getByText(/تنتهي بعد التمديد في/).innerText()).match(/\d{2}\/\d{2}\/\d{4}/)![0];
/** As PostgreSQL adds them: a short month keeps its last day. */
const plusMonths = (from: Date, n: number) => {
  const d = new Date(from);
  d.setUTCDate(1);
  d.setUTCMonth(from.getUTCMonth() + n);
  d.setUTCDate(Math.min(from.getUTCDate(), new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + 1, 0)).getUTCDate()));
  return d;
};

test.describe("the sample panel", () => {
  test("a page past the last one shows the last requests, not «none waits»", async ({ page }) => {
    await page.goto("/design/platform-admin?tab=requests&page=2");
    await expect(page.locator("[data-testid^=request-SR-]")).toHaveCount(2);
    await expect(page.getByText(/لا طلبات بانتظارك/)).toHaveCount(0);
    await page.goto("/design/platform-admin?tab=requests&page=2&empty=1");
    await expect(page.getByText(/لا طلبات بانتظارك/)).toBeVisible();
  });

  test("the late card opens a list of as many companies as it says", async ({ page }) => {
    await page.goto("/design/platform-admin");
    const card = page.getByRole("link", { name: /في المهلة أو قراءة فقط/ }).first();
    const said = Number((await card.innerText()).match(/\d+/)![0]);
    expect(said).toBeGreaterThan(1);
    await card.click();
    await expect(page.getByRole("navigation", { name: "الحالة" }).locator("[aria-current=true]")).toContainText(String(said));
    await expect(page.getByTestId("admin-company")).toHaveCount(said);
  });

  test("the end of an extension is counted from the server's day, whatever the device's clock says", async ({ page }) => {
    await page.clock.setFixedTime(new Date(Date.now() + 40 * DAY));
    await page.goto("/design/platform-admin?tab=companies");
    await clickHydrated(page.getByRole("button", { name: "مدّد: مطعم الواحة" })); // ended two days ago: the months start today
    expect(await saidEnd(page.getByRole("dialog"))).toBe(shown(plusMonths(new Date(), 1)));
  });

  for (const tab of ["credits", "plans", "settings"]) {
    test(`on a phone the current tab is in view: ${tab}`, async ({ page }) => {
      await page.setViewportSize({ width: 390, height: 800 });
      await page.goto(`/design/platform-admin?tab=${tab}`);
      await expect(page.getByRole("navigation", { name: "أقسام لوحة المنصة" }).locator("[aria-current=page]")).toBeInViewport({ ratio: 0.95 });
      expect(await page.evaluate(() => window.scrollY)).toBe(0);
    });
  }
});

test.describe("the panel (database)", () => {
  let skipReason: string | null = "BLOCKER: Supabase was not probed";
  let admin: Page;

  async function sql<T = unknown>(text: string, values: unknown[] = []): Promise<T[]> {
    const db = new Client({ connectionString: process.env.LOCAL_DB_URL });
    await db.connect();
    try {
      return (await db.query(text, values)).rows as T[];
    } finally {
      await db.end();
    }
  }

  async function platformAdmin(browser: Browser): Promise<Page> {
    const [local, domain] = (process.env.E2E_EMAIL ?? "e2e@mizan.test").split("@");
    const email = `${local}+e2e-panel${Date.now()}@${domain}`;
    const page = await (await browser.newContext()).newPage();
    await page.goto("/signup");
    await page.getByLabel("البريد الإلكتروني").fill(email);
    await page.getByLabel("كلمة المرور").fill("E2e-pass-" + Date.now());
    await page.getByRole("button", { name: "أنشئ الحساب" }).click();
    await page.waitForURL("**/onboarding", { timeout: 20_000 });
    await sql("insert into public.platform_admins (user_id) select id from auth.users where email = $1", [email]);
    await page.goto("/admin");
    await enrollOnPage(page);
    await expect(page).toHaveURL(/\/admin$/, { timeout: 20_000 });
    return page;
  }

  /** A company whose subscription ends then («0…»: the list gives the first 50 by name). */
  async function company(ends: string): Promise<{ id: string; name: string }> {
    const id = randomUUID(), name = `0 لوحة ${id.slice(0, 8)}`;
    await sql(`insert into public.companies (id, name, status, plan_code, trial_ends_at, subscription_ends_at, max_branches, max_users, max_terminals)
      values ($1, $2, 'active', 'dukkan', now() - interval '90 days', now() + $3::interval, 1, 3, 1)`, [id, name, ends]);
    return { id, name };
  }
  const endOf = async (id: string) => (await sql<{ ends: Date }>("select subscription_ends_at as ends from public.companies where id = $1", [id]))[0].ends;
  const extensions = async (id: string) => (await sql<{ n: number }>("select count(*)::int as n from public.subscription_events where company_id = $1 and event = 'extended'", [id]))[0].n;

  async function openExtend(at: string, name: string): Promise<Locator> {
    await admin.goto(at);
    await clickHydrated(admin.getByRole("button", { name: `مدّد: ${name}` }));
    return admin.getByRole("dialog", { name: `مدّد: ${name}` });
  }
  /** The next action reaches the server, and its answer never comes back. */
  async function loseOneAnswer() {
    let lost = false;
    await admin.route("**/admin**", async (route) => {
      if (route.request().method() !== "POST" || lost) return route.continue();
      lost = true;
      await route.fetch();
      await route.abort();
    });
  }
  /** Time for a page read again to arrive and take the dialog away, were it to. */
  const settled = () => admin.waitForTimeout(3_000);

  test.beforeAll(async ({ browser }) => {
    test.setTimeout(120_000);
    skipReason = dbSkipReason(await probeSupabase());
    if (!skipReason && !process.env.LOCAL_DB_URL) skipReason = "LOCAL_DB_URL is not set (the platform admin fixture needs the local stack)";
    if (!skipReason) admin = await platformAdmin(browser);
  });
  test.beforeEach(async () => {
    test.skip(skipReason !== null, skipReason ?? "");
    // each load of the panel is seven calls and one admin runs every test: together they pass the 120 calls a minute a member has (private.check_request)
    await sql("delete from private.rate_hits where key in (select 'u:' || user_id from public.platform_admins)");
  });
  test.afterEach(async () => {
    if (skipReason) return;
    await admin.unrouteAll({ behavior: "ignoreErrors" });
    // out of the way: neither among the nearest ends nor among the first 50 names, which the next test and the other specs look in
    await sql("update public.companies set name = 'ييي ' || name, subscription_ends_at = now() + interval '200 days' where name like '0 لوحة %'");
  });
  test.afterAll(async () => { await admin?.context().close(); });

  // in its grace: first on the overview's list, and gone from it, and from the filter, once extended
  for (const [where, at] of [["the overview", "/admin"], ["a status filter", "/admin?tab=companies&state=grace"]]) {
    test(`a refused extension stays said on ${where}, and the next press extends from the end it named`, async () => {
      const co = await company("-2 days -20 hours");
      const dialog = await openExtend(at, co.name);
      await sql("update public.companies set subscription_ends_at = now() + interval '3 months' where id = $1", [co.id]); // a colleague
      await dialog.getByRole("button", { name: "مدّد", exact: true }).click();
      await expect(dialog.getByTestId("recorded-before")).toContainText("لم يُمدَّد شيء الآن", { timeout: 20_000 });
      await settled();
      await expect(dialog.getByTestId("recorded-before")).toContainText("لم يُمدَّد شيء الآن");
      expect(await extensions(co.id)).toBe(0);
      const said = await saidEnd(dialog);
      expect(said).toBe(shown(plusMonths(await endOf(co.id), 1)));
      await dialog.getByRole("button", { name: "مدّد", exact: true }).click();
      await expect(dialog).toBeHidden({ timeout: 20_000 });
      expect(shown(await endOf(co.id))).toBe(said);
      expect(await extensions(co.id)).toBe(1);
      await expect(admin.getByRole("button", { name: `مدّد: ${co.name}`, includeHidden: true })).toHaveCount(0, { timeout: 20_000 }); // read again: it left the list
    });

    test(`a lost answer stays said on ${where}; the repeat adds nothing and says the end the server gave`, async () => {
      const co = await company("-2 days -20 hours");
      const dialog = await openExtend(at, co.name);
      await dialog.getByLabel("عدد الأشهر").fill("2");
      const said = await saidEnd(dialog);
      await loseOneAnswer();
      await dialog.getByRole("button", { name: "مدّد", exact: true }).click();
      await expect(dialog.getByText(/تعذّر الاتصال/)).toBeVisible({ timeout: 20_000 });
      await settled();
      await expect(dialog.getByText(/تعذّر الاتصال/)).toBeVisible();
      expect(await saidEnd(dialog)).toBe(said); // not two months more
      await dialog.getByRole("button", { name: "مدّد", exact: true }).click();
      await expect(dialog).toBeHidden({ timeout: 20_000 });
      const given = shown(await endOf(co.id));
      expect(given).toBe(said);
      expect(await extensions(co.id)).toBe(1);
      await expectNotice(admin, "warning", given);
    });
  }

  /** Runs `during` while this read of the page fails on the server, whatever else works. */
  async function failing(read: string, during: () => Promise<void>) {
    const [{ def }] = await sql<{ def: string }>("select pg_get_functiondef(p.oid) as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = $1", [read]);
    await sql(def.replace(/(\$function\$)[\s\S]*\1/, "$function$ begin raise exception 'the read fails'; end $function$").replace(/\b(STABLE|IMMUTABLE)\b/, "VOLATILE"));
    try {
      await during();
    } finally {
      await sql(def);
    }
  }
  const unread = () => admin.getByText(/تعذّرت قراءة هذا الجزء/);

  // the first read of the page, and one of the section's: N1 of the second review
  for (const read of ["admin_subscription_requests", "admin_company_list"]) {
    test(`an extension that was made stays said when the page cannot be read again (${read})`, async () => {
      const co = await company("-2 days -20 hours");
      const dialog = await openExtend("/admin", co.name);
      await failing(read, async () => {
        await dialog.getByRole("button", { name: "مدّد", exact: true }).click();
        await expect(unread()).toBeVisible({ timeout: 20_000 });
        await admin.waitForTimeout(1_000);
        await expect(notices(admin, "success").filter({ hasText: shown(await endOf(co.id)) })).toBeVisible();
        await expect(admin.getByText(/لم يتغيّر شيء/)).toHaveCount(0); // it did change
        expect(await extensions(co.id)).toBe(1);
      });
      await admin.getByRole("link", { name: "أعد المحاولة" }).click();
      await expect(admin.getByTestId("pending-count")).toBeVisible({ timeout: 20_000 });
    });

    test(`a refused extension stays said when the page cannot be read again (${read})`, async () => {
      const co = await company("-2 days -20 hours");
      const dialog = await openExtend("/admin", co.name);
      await sql("update public.companies set subscription_ends_at = now() + interval '3 months' where id = $1", [co.id]); // a colleague
      await failing(read, async () => {
        await dialog.getByRole("button", { name: "مدّد", exact: true }).click();
        await expect(dialog.getByTestId("recorded-before")).toContainText("لم يُمدَّد شيء الآن", { timeout: 20_000 });
        await settled();
        await expect(dialog.getByTestId("recorded-before")).toContainText("لم يُمدَّد شيء الآن");
        expect(await saidEnd(dialog)).toBe(shown(plusMonths(await endOf(co.id), 1)));
      });
      await dialog.getByRole("button", { name: "ألغِ" }).last().click(); // read again now
      await expect(admin.getByRole("button", { name: `مدّد: ${co.name}`, includeHidden: true })).toHaveCount(0, { timeout: 20_000 });
    });
  }

  test("a company still on the list after a lost answer: the dialog keeps its date, also closed and opened again", async () => {
    const co = await company("40 days");
    const dialog = await openExtend("/admin?tab=companies", co.name);
    const said = await saidEnd(dialog);
    await loseOneAnswer();
    await dialog.getByRole("button", { name: "مدّد", exact: true }).click();
    await expect(dialog.getByText(/تعذّر الاتصال/)).toBeVisible({ timeout: 20_000 });
    await settled();
    expect(await saidEnd(dialog)).toBe(said);
    await dialog.getByRole("button", { name: "ألغِ" }).last().click();
    const line = admin.getByTestId("admin-company").filter({ hasText: co.name });
    await expect(line).toContainText(said, { timeout: 20_000 }); // the page was read again: the extension was made
    await line.getByRole("button", { name: `مدّد: ${co.name}` }).click();
    expect(await saidEnd(dialog)).toBe(said);
    await dialog.getByRole("button", { name: "مدّد", exact: true }).click();
    await expect(dialog).toBeHidden({ timeout: 20_000 });
    await expectNotice(admin, "warning", said);
    expect(shown(await endOf(co.id))).toBe(said);
    expect(await extensions(co.id)).toBe(1);
  });

  test("the last request of the last page is decided: the page before it is shown, not «none waits»", async () => {
    const waiting = async () => (await sql<{ n: number }>("select count(*)::int as n from public.subscription_requests where status = 'pending'"))[0].n;
    const before = await waiting();
    const pages = Math.floor(before / 20) + 1; // full pages after the insert, and one request on the page after them
    for (let i = pages * 20 + 1 - before; i > 0; i--) {
      const co = await company("40 days");
      await sql(`insert into public.subscription_requests (company_id, number, request_id, status, plan_code, period, currency, plan_price, period_price, total, max_branches, created_by)
        select $1::uuid, 'SR-P' || left($1::text, 8), gen_random_uuid(), 'pending', 'dukkan', 'month', 'USD', 0, 0, 0, 1, user_id
          from public.platform_admins limit 1`, [co.id]);
    }
    await admin.goto(`/admin?tab=requests&page=${pages + 1}`);
    const cards = admin.locator("[data-testid^=request-SR-]");
    await expect(cards).toHaveCount(1);
    await hydrated(cards.getByRole("button", { name: "ارفض" }));
    await cards.getByRole("button", { name: "ارفض" }).click();
    const dialog = admin.getByRole("dialog");
    await dialog.getByRole("textbox").fill("تجربة");
    await dialog.locator("button[type=submit]").click();
    await expect(dialog).toBeHidden({ timeout: 20_000 });
    await expect(cards).toHaveCount(20, { timeout: 20_000 });
    await expect(admin.getByText(/لا طلبات بانتظارك/)).toHaveCount(0);
    expect(await waiting()).toBe(pages * 20);
    await sql("delete from public.subscription_requests where number like 'SR-P%'"); // the other specs count what waits
  });
});
