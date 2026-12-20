import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T007 Task 6 (G): an item's stock on hand in the items list and per warehouse on the item page, and the item card link. DB-backed (CI,
// local Supabase, E2E_REQUIRE_SUPABASE=1). Written with the task; it runs on CI.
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

async function signUp(page: Page, email: string) {
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
}

type World = {
  url: string; companyId: string; db: SupabaseClient; code: string; name: string;
  /** the two warehouses with their stock; the item page lists them by warehouse code in code-unit order */
  main: { code: string; branch: string }; kh: { code: string; branch: string };
};

/**
 * An owner with a company and a second branch «فرع الخرطوم» (its warehouse comes with it), and a stock item received through the owner's
 * own session: 5 pieces in the main warehouse and 3 in the Khartoum one (opening stock, the RPC the opening screen calls).
 */
async function world(page: Page): Promise<World> {
  const ownerEmail = testEmail("onhand-owner");
  await signUp(page, ownerEmail);
  await page.getByLabel("اسم الشركة").fill("بقالة الرصيد");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  const url = page.url();
  const companyId = url.split("/").pop()!;
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await db.auth.signInWithPassword({ email: ownerEmail, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => { if (r.error) throw new Error(`${what}: ${r.error.message}`); return r.data; };
  must(await db.rpc("branch_upsert", { p_company_id: companyId, p_branch: { code: "KH", name_ar: "فرع الخرطوم" } }), "branch_upsert");
  const whs = must(await db.from("warehouses").select("id,code,branch_id").eq("company_id", companyId).eq("kind", "normal").order("created_at"), "warehouses") as { id: string; code: string; branch_id: string }[];
  const main = whs.find((x) => x.code !== "KH")!;
  const kh = whs.find((x) => x.code === "KH")!;
  const unit = must(await db.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const code = `OH${stamp().slice(-6)}`;
  const name = "شاي الغزالين 250 جرام";
  must(await db.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code, name_ar: name, kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1, barcodes: [] }],
  } }), "item_upsert");
  must(await db.rpc("opening_stock_apply", { p_company_id: companyId, p_rows: [
    { warehouse_code: main.code, item_code: code, unit: "حبة", qty: "5", unit_cost: "1200" },
    { warehouse_code: kh.code, item_code: code, unit: "حبة", qty: "3", unit_cost: "1200" },
  ] }), "opening");
  return { url, companyId, db, code, name, main: { code: main.code, branch: main.branch_id }, kh: { code: kh.code, branch: kh.branch_id } };
}

/** The owner invites a member of `role` who works on «فرع الخرطوم» only; the member signs up and accepts in a context of its own. */
async function memberOf(owner: Page, browser: Browser, w: World, role: string): Promise<Page> {
  const email = testEmail(`onhand-${role}`);
  await owner.goto(`${w.url}/settings/members`);
  await owner.getByLabel("البريد الإلكتروني").fill(email);
  await owner.getByLabel("الدور").selectOption(role);
  await owner.getByRole("checkbox", { name: "فرع الخرطوم" }).check();
  await owner.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
  const link = await owner.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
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

/** The list row of the item, found by its code. */
const listRow = (page: Page, code: string) => page.getByRole("row").filter({ has: page.getByText(code, { exact: true }) });

test.describe("stock on hand (T007 Task 6, database)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("the list shows 8, the item page one row per warehouse in code order, the item card opens with the code; a chosen branch narrows list, card and report alike; a limited manager sees his warehouse only; no cost word without the permission", async ({ page, browser }) => {
    test.setTimeout(300_000);
    const w = await world(page);

    // the item page's rows in warehouse-code order (code units, as collate "C"), read from the fixture, never assumed
    const byCode = [{ code: w.main.code, qty: "5 حبة" }, { code: w.kh.code, qty: "3 حبة" }].sort((x, y) => (x.code < y.code ? -1 : x.code > y.code ? 1 : 0));

    // from the list, by clicking (no direct link to the item): the total over both warehouses, the whole company's scope
    await page.goto(`${w.url}/inventory/items`);
    const row = listRow(page, w.code);
    await expect(row).toHaveCount(1, { timeout: 20_000 });
    await expect(row.getByTestId("item-on-hand")).toHaveText("8 حبة");
    await expect(page.getByTestId("on-hand-scope")).toHaveText("الرصيد يشمل مخازن: كل الفروع (الشركة كلها)");
    await row.getByRole("link", { name: w.name }).click();
    await expect(page.getByRole("heading", { name: w.name, level: 1 })).toBeVisible({ timeout: 20_000 });
    const card = page.getByTestId("item-stock");
    await expect(card.getByTestId("item-stock-row")).toHaveCount(2);
    await expect(card.getByTestId("item-stock-qty")).toHaveText(byCode.map((x) => x.qty));
    await expect(card.getByTestId("item-stock-total")).toHaveText("8 حبة");
    await expect(card.getByTestId("item-stock-scope")).toHaveText("يشمل مخازن: كل الفروع (الشركة كلها)");

    // the item card: the report opens with the code filled in and the two receipts listed
    await card.getByRole("link", { name: "بطاقة الصنف", exact: true }).click();
    await expect(page).toHaveURL(new RegExp(`/inventory/reports/item-card\\?item=${w.code}`), { timeout: 20_000 });
    await expect(page.getByLabel("رمز الصنف")).toHaveValue(w.code);
    await expect(page.getByRole("cell", { name: "رصيد افتتاحي", exact: true })).toHaveCount(2, { timeout: 20_000 });

    // a branch chosen in the shell (R42): the list cell, the item card's total and the item-card report all cover that branch only
    await page.goto(`${w.url}/inventory/items?branch=${w.kh.branch}`);
    const kRow = listRow(page, w.code);
    await expect(kRow.getByTestId("item-on-hand")).toHaveText("3 حبة", { timeout: 20_000 });
    await expect(page.getByTestId("on-hand-scope")).toHaveText("الرصيد يشمل مخازن: فرع الخرطوم");
    await kRow.getByRole("link", { name: w.name }).click(); // the link carries the branch
    await expect(page).toHaveURL(new RegExp(`branch=${w.kh.branch}`), { timeout: 20_000 });
    const kCard = page.getByTestId("item-stock");
    await expect(kCard.getByTestId("item-stock-qty")).toHaveText(["3 حبة"], { timeout: 20_000 });
    await expect(kCard.getByTestId("item-stock-total")).toHaveText("3 حبة");
    await expect(kCard.getByTestId("item-stock-scope")).toHaveText("يشمل مخازن: فرع الخرطوم");
    await kCard.getByRole("link", { name: "بطاقة الصنف", exact: true }).click();
    await expect(page).toHaveURL(new RegExp(`branch=${w.kh.branch}`), { timeout: 20_000 });
    await expect(page.getByTestId("report-scope")).toHaveText("فرع الخرطوم", { timeout: 20_000 });
    await expect(page.getByRole("cell", { name: "رصيد افتتاحي", exact: true })).toHaveCount(1, { timeout: 20_000 });
    await expect(page.locator(".mz-dl__row").filter({ hasText: "رصيد آخر الفترة" }).locator("dd")).toHaveText("3");

    // a branch manager limited to Khartoum: his warehouse only, labelled with his branch (as his reports are)
    const manager = await memberOf(page, browser, w, "branch_manager");
    await manager.goto(`${w.url}/inventory/items`);
    const mRow = listRow(manager, w.code);
    await expect(mRow.getByTestId("item-on-hand")).toHaveText("3 حبة", { timeout: 20_000 });
    await expect(manager.getByTestId("on-hand-scope")).toHaveText("الرصيد يشمل مخازن: فرع الخرطوم");
    await mRow.getByRole("link", { name: w.name }).click();
    const mCard = manager.getByTestId("item-stock");
    await expect(mCard.getByTestId("item-stock-row")).toHaveCount(1, { timeout: 20_000 });
    await expect(mCard.getByTestId("item-stock-qty")).toHaveText(["3 حبة"]);
    await expect(mCard.getByTestId("item-stock-scope")).toHaveText("يشمل مخازن: فرع الخرطوم");

    // a storekeeper (no inventory.cost.view): quantities, and no cost word on either screen
    const store = await memberOf(page, browser, w, "storekeeper");
    await store.goto(`${w.url}/inventory/items`);
    const sRow = listRow(store, w.code);
    await expect(sRow.getByTestId("item-on-hand")).toHaveText("3 حبة", { timeout: 20_000 });
    await expect(store.getByRole("main")).not.toContainText("تكلفة");
    await sRow.getByRole("link", { name: w.name }).click();
    await expect(store.getByTestId("item-stock").getByTestId("item-stock-qty")).toHaveText(["3 حبة"], { timeout: 20_000 });
    await expect(store.getByRole("main")).not.toContainText("تكلفة");
  });
});
