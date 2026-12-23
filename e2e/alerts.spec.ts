import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page, Route } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T7-D Task 12 against a real database (CI: local stack, E2E_REQUIRE_SUPABASE=1; elsewhere it names why it skips). Written for CI; NOT run
// where it was written (no browser or database there). An item below its minimum and a customer debt past its due date: the bell shows 2,
// the page is complete before the bell's read is even answered (the read is held until the page has loaded), «الديون المتأخرة على العملاء»
// opens the debts page; a cashier's bell has the stock alert and not the debts.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};

async function signIn(email: string): Promise<SupabaseClient> {
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await db.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  return db;
}

/** YYYY-MM-DD of `days` days before today (UTC; the debt is 30 days overdue, far from any time-zone edge). */
const daysAgo = (days: number) => new Date(Date.now() - days * 86_400_000).toISOString().slice(0, 10);

type World = { companyId: string; owner: SupabaseClient };

/**
 * An owner with a one-branch company; an item with a minimum of 10 and 5 in stock (below its minimum); a customer whose opening debt of
 * 20,000 fell due 30 days ago (customer_opening_set, the screen's own RPC). Nothing else is due or low; the company is a new trial (14 days:
 * no subscription alert) without a dollar rate (no stale-rate alert).
 */
async function world(page: Page): Promise<World> {
  const email = testEmail("alerts-owner");
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  await page.getByLabel("اسم الشركة").fill("بقالة النيل");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  const companyId = page.url().split("/").pop()!;
  const owner = await signIn(email);
  const wh = must(await owner.from("warehouses").select("code").eq("company_id", companyId).eq("kind", "normal").single(), "warehouse") as { code: string };
  const unit = must(await owner.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const itemCode = `SUG${stamp().slice(-6)}`;
  must(await owner.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code: itemCode, name_ar: "سكر كنانة 1 كيلو", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    min_stock: 10, units: [{ unit_id: unit.id, factor: 1 }],
  } }), "item_upsert");
  must(await owner.rpc("opening_stock_apply", { p_company_id: companyId, p_rows: [{ warehouse_code: wh.code, item_code: itemCode, unit: "حبة", qty: "5", unit_cost: "3000" }] }), "opening stock");
  const customer = must(await owner.rpc("customer_upsert", { p_company_id: companyId, p_customer: {
    name: "محمد أحمد", currency: "SDG", credit_limit: 1000000, payment_terms_days: 30,
  } }), "customer_upsert") as { id: string };
  must(await owner.rpc("customer_opening_set", { p_company_id: companyId, p_opening: {
    request_id: crypto.randomUUID(), customer_id: customer.id, lines: [{ amount: 20000, due_date: daysAgo(30) }],
  } }), "customer opening");
  return { companyId, owner };
}

/** A member of `role` for the main branch, invited by the owner and signed up in a new browser context (as pos-review.spec.ts). */
async function invite(ownerPage: Page, browser: Browser, w: World, role: string): Promise<Page> {
  const email = testEmail(`alerts-${role}`);
  await ownerPage.goto(`/${w.companyId}/settings/members`);
  await ownerPage.getByLabel("البريد الإلكتروني").fill(email);
  await ownerPage.getByLabel("الدور").selectOption(role);
  await ownerPage.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await ownerPage.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
  const link = await ownerPage.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
  const page = await (await browser.newContext()).newPage();
  await page.goto(link);
  await page.getByRole("link", { name: "أنشئ حساباً" }).click();
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.getByRole("button", { name: "اقبل الدعوة" }).click();
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  return page;
}

/** The bell's read: a GET of /api/alerts/counts (a route handler, not a Server Action, so it never queues a save). */
const isAction = (route: Route) => route.request().method() === "GET" && new URL(route.request().url()).pathname === "/api/alerts/counts";

// the bell's accessible name: «التنبيهات» alone, or «التنبيهات: <n>» (alerts.bellWithCount). Only the visible bell matches a role query:
// the phone bar's copy is hidden on a wide screen and the side menu's below 1024px.
const bell = (page: Page, n: number) => page.getByRole("button", { name: `التنبيهات: ${n}`, exact: true });

test.describe("alerts bell", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("a low item and an overdue debt: the bell shows 2 after the page, and «الديون» opens the debts", async ({ page, browser }) => {
    const w = await world(page);

    // a fresh tab (no 10-minute memory): the bell's read is held until the page has loaded
    const fresh = await (await browser.newContext({ storageState: await page.context().storageState() })).newPage();
    const held: Route[] = [];
    let holding = true;
    await fresh.route("**/*", (route) => (holding && isAction(route) ? void held.push(route) : route.fallback()));
    await fresh.goto(`/${w.companyId}`, { waitUntil: "load" });
    await expect(fresh.getByRole("heading", { name: "صباح الخير" })).toBeVisible();
    // the page is complete while the bell's read is still unanswered (it may not even have been sent yet: it waits for idle)
    await expect(fresh.getByRole("button", { name: "التنبيهات", exact: true })).toBeVisible();
    await expect.poll(() => held.length, { message: "the bell reads its counts once the page is idle", timeout: 15_000 }).toBeGreaterThan(0);
    // release: stop holding first, then let the held requests go (unroute would hand them back as already handled)
    holding = false;
    for (const r of held.splice(0)) await r.continue();

    await expect(bell(fresh, 2)).toBeVisible({ timeout: 15_000 });
    await clickHydrated(bell(fresh, 2));
    const panel = fresh.getByRole("dialog", { name: "التنبيهات" });
    await expect(panel.getByRole("link", { name: "أصناف تحت الحد الأدنى" })).toBeVisible();
    await panel.getByRole("link", { name: "الديون المتأخرة على العملاء" }).click();
    await expect(fresh).toHaveURL(/\/sales\/debts/);
    await expect(fresh.getByRole("dialog", { name: "التنبيهات" })).toHaveCount(0);
  });

  test("a cashier's bell has the stock alert and not the debts", async ({ page, browser }) => {
    const w = await world(page);
    const cashier = await invite(page, browser, w, "cashier");
    await cashier.goto(`/${w.companyId}`);
    await expect(bell(cashier, 1)).toBeVisible({ timeout: 15_000 });
    await clickHydrated(bell(cashier, 1));
    const panel = cashier.getByRole("dialog", { name: "التنبيهات" });
    await expect(panel.getByRole("link", { name: "أصناف تحت الحد الأدنى" })).toBeVisible();
    await expect(panel.getByRole("link", { name: "الديون المتأخرة على العملاء" })).toHaveCount(0);
  });
});
