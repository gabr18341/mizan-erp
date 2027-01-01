import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import { Client } from "pg";
import type { Browser, Page, Response } from "@playwright/test";
import { SUPABASE_URL, dbSkipReason, probeSupabase, readBody, joinByInvite } from "./support";
import { clickHydrated } from "./hydration";
import { selectField } from "./search-select";

// Manual stock vouchers (إذن صرف / إذن إضافة) against a real database (CI: local stack, E2E_REQUIRE_SUPABASE=1; elsewhere it names why it
// skips). The owner receives stock with a receipt voucher, a storekeeper (who may post by default) issues some with an issue voucher: the
// balances move both times; a member without inventory.cost.view never sees a cost column nor any cost in a response.
const PASSWORD = "E2e-pass-" + Date.now();
const PIN = "4826";
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};
// the item picker: found by its combobox role, because its open result list (a listbox) carries the same name
const PICKER = "أضف صنفاً بالاسم أو الرمز أو الباركود";

// Cost words, keys and the fixture's figure: none may reach a member without inventory.cost.view, in any response.
// the fixture's unit cost and the document values the storekeeper's flows produce (10 pieces sent, 3 and 4 written off)
const COST_LEAK = /cost_amount|avg_cost|last_cost|stock_value|cost_base|unit_cost|avgCost|lastCost|unitCost|تكلفة الوحدة|متوسط التكلفة|7350\.25|7,350\.25|73502\.5|73,502\.5|22050\.75|22,050\.75|(?<![\w-])29,?401(?![\w-])/;
const CP1252 = "€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008dŽ\u008f\u0090‘’“”•–—˜™š›œ\u009džŸ";
/** RSC flight bodies come without a charset, so the browser protocol hands them over as Windows-1252: map back to bytes, read as UTF-8. */
function fromWindows1252(text: string): string {
  const bytes: number[] = [];
  for (const ch of text) {
    const code = ch.codePointAt(0)!;
    const i = CP1252.indexOf(ch);
    if (i >= 0) bytes.push(0x80 + i);
    else if (code <= 0xff) bytes.push(code);
    else return text;
  }
  return Buffer.from(bytes).toString("utf8");
}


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

type World = { url: string; companyId: string; ownerEmail: string; db: SupabaseClient; main: { branch: string; warehouse: string }; kh: { branch: string; warehouse: string }; itemId: string; code: string };

/**
 * An owner with a company, a second branch «فرع الخرطوم» (its warehouse comes with it), the owner's PIN, an item «سكر الأمل» and 50
 * pieces of it in the main warehouse at a known cost (opening stock through the owner's own session).
 */
async function world(page: Page): Promise<World> {
  const ownerEmail = testEmail("stock-owner");
  await signUp(page, ownerEmail);
  await page.getByLabel("اسم الشركة").fill("بقالة الأمل");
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
  must(await db.rpc("member_set_pin", { p_company_id: companyId, p_pin: PIN }), "member_set_pin");
  const whs = must(await db.from("warehouses").select("id,code,branch_id").eq("company_id", companyId).eq("kind", "normal").order("created_at"), "warehouses") as { id: string; code: string; branch_id: string }[];
  const mainWh = whs.find((w) => w.code !== "KH")!;
  const khWh = whs.find((w) => w.code === "KH")!;
  const unit = must(await db.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const code = `SUG${stamp().slice(-6)}`;
  const item = must(await db.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code, name_ar: "سكر الأمل 1 كيلو", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1, barcodes: [] }],
  } }), "item_upsert") as { id: string };
  must(await db.rpc("opening_stock_apply", { p_company_id: companyId, p_rows: [{ warehouse_code: mainWh.code, item_code: code, unit: "حبة", qty: "50", unit_cost: "7350.25" }] }), "opening");
  return { url, companyId, ownerEmail, db, main: { branch: mainWh.branch_id, warehouse: mainWh.id }, kh: { branch: khWh.branch_id, warehouse: khWh.id }, itemId: item.id, code };
}

/** The owner invites a storekeeper who works on ONE branch (its checkbox name); the member signs up and accepts in a context of its own. */
async function storekeeperOf(owner: Page, browser: Browser, w: World, branchName: string, viewport?: { width: number; height: number }, role = "storekeeper"): Promise<Page> {
  const email = testEmail("store");
  await owner.goto(`${w.url}/settings/members`);
  await owner.getByLabel("البريد الإلكتروني").fill(email);
  await owner.getByLabel("الدور").selectOption(role);
  await owner.getByRole("checkbox", { name: branchName }).check();
  await owner.getByRole("button", { name: "أرسل الدعوة" }).click();
  const link = await owner.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
  const page = await (await browser.newContext(viewport ? { viewport } : {})).newPage();
  await joinByInvite(page, link, PASSWORD);
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  return page;
}

/** Collects every response body the page receives (documents, flight, actions, routes) for the cost check. */
function capture(page: Page) {
  const pending: Promise<{ text: string; url: string; unreadable: boolean }>[] = [];
  page.on("response", (r: Response) => {
    if (r.status() >= 300 && r.status() < 400) return;
    // code, styles and fonts are the same for every member (they name keys such as unit_cost in the opening screen's code); what is
    // checked is what the server answers for THIS member: documents, RSC flight, server actions and route handlers
    if (/\/_next\/static\/|\.(woff2?|png|ico|svg|css)(\?|$)/.test(r.url())) return;
    pending.push(readBody(r, page.context()).then((b) => ({ ...b, text: fromWindows1252(b.text) })));
  });
  return async () => {
    const all = await Promise.all(pending);
    // a body lost to a reload, an offline switch or a hard navigation is empty here (readBody, not strict); a readable replay is scanned
    return all.map((b) => b.text).join("\n");
  };
}

async function addLine(page: Page, code: string, qty: string) {
  const picker = page.getByRole("combobox", { name: PICKER });
  await picker.fill(code);
  await picker.press("Enter");
  const q = page.getByLabel(/^الكمية — سكر الأمل/).last();
  await expect(q).toBeVisible();
  await q.fill(qty);
}


test.describe("stock vouchers with the database", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("receipt then issue: the owner receives 10 pieces (cost from the average), a storekeeper issues 4; balances change each time; the storekeeper never sees a cost", async ({ page, browser }) => {
    test.setTimeout(300_000);
    const w = await world(page);
    const balance = async (p: Page, expected: string) => {
      await p.goto(`${w.url}/inventory/reports/balances`);
      const row = p.getByRole("row").filter({ has: p.getByText(w.code, { exact: true }) });
      await expect(row.getByRole("cell", { name: `${expected} حبة`, exact: true }).first()).toBeVisible({ timeout: 20_000 });
    };
    await balance(page, "50");

    // 1. the owner's receipt voucher: the cost column is there, prefilled with the average; nothing typed, so the server uses the average
    await page.goto(`${w.url}/inventory/receipt-vouchers/new?branch=${w.main.branch}`);
    await expect(page.getByRole("heading", { level: 1, name: "إذن إضافة جديد" })).toBeVisible();
    await addLine(page, w.code, "10");
    await expect(page.getByRole("columnheader", { name: "تكلفة الوحدة" })).toBeVisible();
    await expect(page.getByLabel(/^تكلفة الوحدة — سكر الأمل/)).toHaveValue("7350.25", { timeout: 15_000 });
    await clickHydrated(page.getByRole("button", { name: "احفظ المسودة" }));
    await expect(page).toHaveURL(/\/inventory\/receipt-vouchers\/[0-9a-f-]{36}/, { timeout: 20_000 });
    await expect(page.getByText("مسودة", { exact: true }).first()).toBeVisible();
    await clickHydrated(page.getByRole("button", { name: "رحّل إذن الإضافة" }));
    await page.getByRole("dialog").getByRole("button", { name: "رحّل إذن الإضافة" }).click();
    await expect(page.getByText("رُحِّل الإذن.")).toBeVisible({ timeout: 20_000 });
    await expect(page.getByText("مرحَّل", { exact: true }).first()).toBeVisible({ timeout: 20_000 });
    // posted: read-only
    await expect(page.getByRole("button", { name: "احفظ المسودة" })).toHaveCount(0);
    await balance(page, "60");

    // 2. a storekeeper of the main branch prepares AND posts an issue voucher (inventory.voucher.post is his by default)
    const store = await storekeeperOf(page, browser, w, "الفرع الرئيسي");
    const responses = capture(store);
    await store.goto(`${w.url}/inventory/issue-vouchers/new`);
    await expect(store.getByRole("heading", { level: 1, name: "إذن صرف جديد" })).toBeVisible({ timeout: 20_000 });
    await addLine(store, w.code, "4");
    await clickHydrated(store.getByRole("button", { name: "احفظ المسودة" }));
    await expect(store).toHaveURL(/\/inventory\/issue-vouchers\/[0-9a-f-]{36}/, { timeout: 20_000 });
    await clickHydrated(store.getByRole("button", { name: "رحّل إذن الصرف" }));
    await store.getByRole("dialog").getByRole("button", { name: "رحّل إذن الصرف" }).click();
    await expect(store.getByText("رُحِّل الإذن.")).toBeVisible({ timeout: 20_000 });
    await balance(page, "56");

    // T011: the voucher's own slip, inside its page: its paper has the item and two signature boxes; the list of every slip has the owner's receipt too
    const slips = store.getByRole("listitem").filter({ has: store.getByRole("link", { name: "اطبع" }) });
    await expect(slips).toHaveCount(1, { timeout: 20_000 });
    await expect(slips).toContainText("صنف واحد");
    await slips.getByRole("link", { name: "اطبع" }).click();
    const sheet = store.getByTestId("slip-paper");
    await expect(sheet.getByRole("heading", { level: 1, name: "إذن صرف" })).toBeVisible({ timeout: 20_000 });
    await expect(sheet).toContainText(/سكر الأمل 1 كيلو/);
    await expect(sheet).toContainText("المستلم");
    await store.goto(`${w.url}/inventory/slips`);
    await expect(store.getByTestId(/^slip-/)).toHaveCount(3, { timeout: 20_000 });
    await expect(store.getByRole("columnheader", { name: "القيمة" })).toHaveCount(0);
    await store.goto(`${w.url}/inventory/slips?direction=out`);
    await expect(store.getByTestId(/^slip-/)).toHaveCount(1, { timeout: 20_000 });
    await store.getByTestId(/^slip-/).getByRole("link", { name: "افتح" }).click();
    await expect(store.getByTestId(`line-${w.code}`)).toContainText("4 حبة", { timeout: 20_000 });
    // the item's card leads back to the same slip; the owner sees the value (4 pieces at 7,350.25)
    await store.getByTestId(`line-${w.code}`).getByRole("link").click();
    await expect(store.getByRole("link", { name: "إذن صرف", exact: true })).toHaveAttribute("href", /\/inventory\/slips\/stock_voucher\..+\.out/, { timeout: 20_000 });
    await page.goto(`${w.url}/inventory/slips?direction=out`);
    await expect(page.getByTestId(/^slip-/)).toContainText("29,401", { timeout: 20_000 });

    // the Excel file of the list: the same three slips, the value for the owner alone
    const file = async (p: Page) => (await (await p.request.get(`${w.url.replace(/\/[0-9a-f-]{36}$/, "")}/api/inventory/slips/export?company=${w.companyId}`)).text()).trim().split("\r\n");
    const [mine, his] = [await file(page), await file(store)];
    expect([mine.length, his.length]).toEqual([4, 4]);
    expect(mine[0]).toContain("القيمة");
    expect(mine.join("\n")).toContain("29401");
    expect(his.join("\n")).not.toMatch(/القيمة|29401/);

    // 3. no cost for him: on the list, the editor and the posted voucher, and in every response
    // the list opens on the drafts tab; the owner's receipt is posted, so the posted tab is where the storekeeper sees it
    await store.goto(`${w.url}/inventory/receipt-vouchers?tab=posted`);
    await expect(store.getByRole("link", { name: /^RCT-|^ADD-/ }).first()).toBeVisible({ timeout: 20_000 });
    await expect(store.getByRole("columnheader", { name: "إجمالي التكلفة" })).toHaveCount(0);
    await store.goto(`${w.url}/inventory/receipt-vouchers/new`);
    await expect(store.getByRole("heading", { level: 1, name: "إذن إضافة جديد" })).toBeVisible({ timeout: 20_000 });
    await addLine(store, w.code, "1");
    await expect(store.getByRole("columnheader", { name: /تكلفة/ })).toHaveCount(0);
    expect(await store.locator("main").innerText()).not.toMatch(/تكلفة/);
    // the route that gives the average refuses him, with no figure
    const probe = await store.request.get(`${w.url.replace(/\/[0-9a-f-]{36}$/, "")}/api/inventory/item-cost?company=${w.companyId}&item=${w.itemId}`);
    expect(probe.status()).toBe(403);
    expect(await probe.text()).not.toMatch(/(?<![0-9a-f-])7,?350(?![0-9a-f-])|avgCostBase":"/);
    expect(await responses()).not.toMatch(COST_LEAK);
    // a figure, not part of an id: a random uuid can start with 7350
    expect(await responses()).not.toMatch(/(?<![0-9a-f-])(?:73,?502|7,?350)(?![0-9a-f-])/);
  });

  test("all branches shown (O36): a new receipt starts in the main branch's warehouse, though KH sorts first by code", async ({ page }) => {
    test.setTimeout(120_000);
    const w = await world(page);
    await page.goto(`${w.url}/inventory/receipt-vouchers/new`);
    await expect(page.getByRole("heading", { level: 1, name: "إذن إضافة جديد" })).toBeVisible();
    // the searchable field shows «warehouse — branch»: exactly the main warehouse, then Khartoum's
    const nameOf = async (id: string) => ((await w.db.from("warehouses").select("name_ar").eq("id", id).single()).data as { name_ar: string }).name_ar;
    const main = `${await nameOf(w.main.warehouse)} — الفرع الرئيسي`;
    const kh = `${await nameOf(w.kh.warehouse)} — فرع الخرطوم`;
    await expect(selectField(page, "المخزن")).toHaveValue(main);
    // the same for a write-off
    await page.goto(`${w.url}/inventory/write-offs/new`);
    await expect(selectField(page, "المخزن")).toHaveValue(main);
    // a branch chosen in the shell is kept
    await page.goto(`${w.url}/inventory/receipt-vouchers/new?branch=${w.kh.branch}`);
    await expect(selectField(page, "المخزن")).toHaveValue(kh);
  });

  test("a back-dated receipt (O32): saved with yesterday's date, the draft keeps it, posting uses it; the list and the header show the document date, the real days stay beside it", async ({ page }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    // the company's calendar days (Khartoum), as the screen shows them: today and yesterday
    const day = (offset: number) => {
      const p = Object.fromEntries(new Intl.DateTimeFormat("en-GB", { timeZone: "Africa/Khartoum", year: "numeric", month: "2-digit", day: "2-digit" }).formatToParts(new Date(Date.now() + offset * 86_400_000)).map((x) => [x.type, x.value]));
      return `${p.day}/${p.month}/${p.year}`;
    };
    const today = day(0);
    const yesterday = day(-1);
    // a company made today has this year only: on 1 January yesterday needs the year before (the fixture's own insert; LOCAL_DB_URL is the CI stack's)
    if (yesterday.slice(-4) !== today.slice(-4)) {
      test.skip(!process.env.LOCAL_DB_URL, "LOCAL_DB_URL is not set (on 1 January the fixture needs the year before)");
      const pg = new Client({ connectionString: process.env.LOCAL_DB_URL });
      await pg.connect();
      try {
        await pg.query(`with y as (insert into public.fiscal_years (company_id, start_date, end_date) values ($1::uuid, make_date($2::int, 1, 1), make_date($2::int, 12, 31)) returning id)
          insert into public.fiscal_periods (company_id, fiscal_year_id, start_date, end_date)
          select $1::uuid, y.id, make_date($2, m, 1), (make_date($2, m, 1) + interval '1 month' - interval '1 day')::date from y, generate_series(1, 12) m`, [w.companyId, Number(yesterday.slice(-4))]);
      } finally {
        await pg.end();
      }
    }
    // an item without an opening balance: the opening of the world's item is dated 1 January, and nothing of an item is dated before its opening
    const unit = await w.db.from("units").select("id").eq("company_id", w.companyId).eq("name_ar", "حبة").single();
    const code = `NEW${stamp().slice(-6)}`;
    const made = await w.db.rpc("item_upsert", { p_company_id: w.companyId, p_item: {
      code, name_ar: "سكر الأمل 5 كيلو", kind: "stock", base_unit_id: unit.data?.id, price_currency: "SDG", track_batches: false, is_weighed: false,
      units: [{ unit_id: unit.data?.id, factor: 1, barcodes: [] }],
    } });
    if (made.error) throw new Error(`item_upsert: ${made.error.message}`);
    await page.goto(`${w.url}/inventory/receipt-vouchers/new?branch=${w.main.branch}`);
    await addLine(page, code, "10");
    await page.getByLabel(/^تكلفة الوحدة — سكر الأمل/).fill("7350.25");   // it has no average yet
    const field = page.getByLabel("تاريخ الإذن", { exact: true });
    await expect(field).toHaveValue(today, { timeout: 15_000 });
    await field.fill(yesterday);
    await expect(page.getByText("يُسجَّل المستند بهذا التاريخ السابق")).toBeVisible();
    await clickHydrated(page.getByRole("button", { name: "احفظ المسودة" }));
    await expect(page).toHaveURL(/\/inventory\/receipt-vouchers\/[0-9a-f-]{36}/, { timeout: 20_000 });
    // the draft keeps the date it was saved with
    await expect(page.getByLabel("تاريخ الإذن", { exact: true })).toHaveValue(yesterday);
    await clickHydrated(page.getByRole("button", { name: "رحّل إذن الإضافة" }));
    await page.getByRole("dialog").getByRole("button", { name: "رحّل إذن الإضافة" }).click();
    await expect(page.getByText("رُحِّل الإذن.")).toBeVisible({ timeout: 20_000 });
    // posted: the header names the document date, and the real creation day is its own fact
    const header = page.locator("main").first();
    await expect(header).toContainText("تاريخ الإذن");
    await expect(header).toContainText(yesterday);
    await expect(header).toContainText(today);
    // the list: the voucher date column says yesterday, the creation column today
    await page.goto(`${w.url}/inventory/receipt-vouchers?tab=posted`);
    const row = page.getByRole("row").filter({ has: page.getByRole("link", { name: /^RCT-|^ADD-/ }) }).first();
    await expect(row).toContainText(yesterday, { timeout: 20_000 });
    await expect(row).toContainText(today);
    // the stock moved by the posting (10), on today's position
    await page.goto(`${w.url}/inventory/reports/balances`);
    const balance = page.getByRole("row").filter({ has: page.getByText(code, { exact: true }) });
    await expect(balance.getByRole("cell", { name: "10 حبة", exact: true }).first()).toBeVisible({ timeout: 20_000 });
  });

  test("negative stock off: a voucher for more than the balance is refused at posting with the stock sentence on its line, stays a draft, and moves nothing", async ({ page }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    // the setting is companies.settings.allow_negative_stock, written through company_update_settings (owner session)
    const set = await w.db.rpc("company_update_settings", { p_company_id: w.companyId, p_settings: { allow_negative_stock: false } });
    if (set.error) throw new Error(`company_update_settings: ${set.error.message}`);
    await page.goto(`${w.url}/inventory/issue-vouchers/new?branch=${w.main.branch}`);
    await addLine(page, w.code, "500");
    await clickHydrated(page.getByRole("button", { name: "احفظ المسودة" }));
    await expect(page).toHaveURL(/\/inventory\/issue-vouchers\/[0-9a-f-]{36}/, { timeout: 20_000 });
    await clickHydrated(page.getByRole("button", { name: "رحّل إذن الصرف" }));
    const dialog = page.getByRole("dialog");
    await dialog.getByRole("button", { name: "رحّل إذن الصرف" }).click();
    await expect(dialog.getByText(/السطر 1: الرصيد لا يكفي: المتاح 50 والمطلوب 500/)).toBeVisible({ timeout: 20_000 });
    await expect(page.getByText("رُحِّل الإذن.")).toHaveCount(0);
    expect(await page.locator("body").innerText()).not.toMatch(/INSUFFICIENT_STOCK|VALIDATION_FAILED/);
    // still a draft; the balance is untouched
    await dialog.getByRole("button", { name: "عُد" }).first().click();
    await expect(page.getByText("مسودة", { exact: true }).first()).toBeVisible();
    await page.goto(`${w.url}/inventory/reports/balances`);
    const row = page.getByRole("row").filter({ has: page.getByText(w.code, { exact: true }) });
    await expect(row.getByRole("cell", { name: "50 حبة", exact: true }).first()).toBeVisible({ timeout: 20_000 });
  });
});
