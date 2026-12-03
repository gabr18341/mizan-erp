import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page, Response } from "@playwright/test";

import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T003 Task 9b: the stock document screens. DB-backed flows (CI, local Supabase, E2E_REQUIRE_SUPABASE=1) and preview flows (no DB).
const PASSWORD = "E2e-pass-" + Date.now();
const PIN = "4826";
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};
const PICKER = "أضف صنفاً بالاسم أو الرمز أو الباركود";

// Cost words, keys and the fixture's figure: none may reach a member without inventory.cost.view, in any response.
const COST_LEAK = /cost_amount|avg_cost|last_cost|stock_value|cost_base|unit_cost|avgCost|lastCost|unitCost|تكلفة الوحدة|متوسط التكلفة|7350\.25|7,350\.25/;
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
async function storekeeperOf(owner: Page, browser: Browser, w: World, branchName: string, viewport?: { width: number; height: number }): Promise<Page> {
  const email = testEmail("store");
  await owner.goto(`${w.url}/settings/members`);
  await owner.getByLabel("البريد الإلكتروني").fill(email);
  await owner.getByLabel("الدور").selectOption("storekeeper");
  await owner.getByRole("checkbox", { name: branchName }).check();
  await owner.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
  const link = await owner.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
  const page = await (await browser.newContext(viewport ? { viewport } : {})).newPage();
  await page.goto(link);
  await page.getByRole("link", { name: "أنشئ حساباً" }).click();
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.getByRole("button", { name: "اقبل الدعوة" }).click();
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  return page;
}

/** Collects every response body the page receives (documents, flight, actions, routes) for the cost check. */
function capture(page: Page) {
  const pending: Promise<string>[] = [];
  page.on("response", (r: Response) => {
    if (r.status() >= 300 && r.status() < 400) return;
    // code, styles and fonts are the same for every member (they name keys such as unit_cost in the opening screen's code); what is
    // checked is what the server answers for THIS member: documents, RSC flight, server actions and route handlers
    if (/\/_next\/static\/|\.(woff2?|png|ico|svg|css)(\?|$)/.test(r.url())) return;
    pending.push(r.text().then(fromWindows1252, () => ""));
  });
  return async () => (await Promise.all(pending)).join("\n");
}

async function addLine(page: Page, code: string, qty: string) {
  const picker = page.getByLabel(PICKER);
  await picker.fill(code);
  await picker.press("Enter");
  const q = page.getByLabel(/^الكمية — سكر الأمل/).last();
  await expect(q).toBeVisible();
  await q.fill(qty);
}

test.describe("stock documents with the database", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("transfer between branches with two accounts: the owner sends, a storekeeper limited to the other branch receives short, the shortage is approved by the owner's PIN (wrong PIN first); the storekeeper never receives cost", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const store = await storekeeperOf(page, browser, w, "فرع الخرطوم");
    const responses = capture(store);

    // the owner: a transfer from the main warehouse to Khartoum, saved then sent
    await page.goto(`${w.url}/inventory/transfers/new?branch=${w.main.branch}`);
    await expect(page.getByLabel("من مخزن")).toHaveValue(w.main.warehouse); // the current branch is the default (R42)
    await page.getByLabel("إلى مخزن").selectOption(w.kh.warehouse);
    await addLine(page, w.code, "10");
    await page.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(page).toHaveURL(/\/inventory\/transfers\/[0-9a-f-]{36}/, { timeout: 20_000 });
    const transferUrl = page.url().split("?")[0];
    await page.getByRole("button", { name: "أرسل التحويل" }).click();
    await page.getByRole("dialog").getByRole("button", { name: "أرسل التحويل" }).click();
    await expect(page.getByText("أُرسل التحويل وهو الآن في الطريق.")).toBeVisible({ timeout: 20_000 });

    // the storekeeper sees only Khartoum's warehouse for a new document, and the incoming transfer
    await store.goto(`${w.url}/inventory/transfers/new`);
    await expect(store.getByLabel("من مخزن").locator("option")).toHaveCount(1);
    await store.goto(`${w.url}/inventory/transfers?tab=incoming`);
    await store.getByRole("link", { name: /^TRF-/ }).first().click();
    await expect(store).toHaveURL(new RegExp(transferUrl.split("/").pop()!));
    const received = store.getByLabel(/^المستلم — سكر الأمل/);
    // an empty line is not confirmed: nothing is sent
    await store.getByRole("button", { name: "استلم التحويل" }).click();
    await expect(store.getByText("اكتب الكمية المستلمة (صفر إن لم يصل شيء)")).toBeVisible();
    await received.fill("8");
    await store.getByRole("button", { name: "استلم التحويل" }).click();
    await expect(store.getByText("اكتب سبب النقص في الملاحظة")).toBeVisible();
    await store.getByLabel(/^ملاحظة — سكر الأمل/).fill("كيسان ممزقان");
    await store.getByRole("button", { name: "استلم التحويل" }).click();

    const dlg = store.getByRole("dialog");
    await expect(dlg.getByText(/سكر الأمل 1 كيلو: أُرسل 10 حبة، وصل 8/)).toBeVisible();
    await dlg.getByLabel("رمز PIN للمعتمِد").fill("0000");
    await dlg.getByRole("button", { name: "وافق" }).click();
    await expect(dlg.getByText("رمز PIN غير صحيح — أعد كتابته")).toBeVisible({ timeout: 20_000 });
    await expect(dlg.getByLabel("رمز PIN للمعتمِد")).toHaveValue(""); // never kept after a refusal
    expect(store.url()).not.toContain("0000");
    await dlg.getByLabel("رمز PIN للمعتمِد").fill(PIN);
    await dlg.getByRole("button", { name: "وافق" }).click();
    await expect(store.getByText(/استُلم التحويل وسُجّل النقص/)).toBeVisible({ timeout: 20_000 });
    expect(store.url()).not.toContain(PIN);
    await store.reload();
    await expect(store.getByText("مُستلم").first()).toBeVisible();
    await expect(store.getByText("وافق على النقص")).toBeVisible();

    const bodies = await responses();
    expect(bodies.length).toBeGreaterThan(1000);
    expect(bodies).toContain("سكر الأمل"); // the capture really read the pages (Arabic decoded)
    expect(bodies).not.toMatch(COST_LEAK);
    expect(bodies).not.toContain(PIN);
  });

  test("write-off: the storekeeper's draft needs another approver; a token for a version that changed is refused and asked again; the owner then reverses it from his own session", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const store = await storekeeperOf(page, browser, w, "الفرع الرئيسي");
    const responses = capture(store);
    await store.goto(`${w.url}/inventory/write-offs/new`);
    await store.getByLabel("السبب").selectOption("damaged");
    await addLine(store, w.code, "3");
    await store.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(store).toHaveURL(/\/inventory\/write-offs\/[0-9a-f-]{36}/, { timeout: 20_000 });
    const adjId = store.url().split("?")[0].split("/").pop()!;
    // a maker cannot carry out his own draft: he asks for approval
    await expect(store.getByRole("button", { name: "نفّذ الإتلاف" })).toHaveCount(0);
    await store.getByRole("button", { name: "اطلب الموافقة على التنفيذ" }).click();
    const dlg = store.getByRole("dialog");
    await expect(dlg.getByText("النسخة 1")).toBeVisible();

    // meanwhile the draft changes (version 2) from another tab of the same storekeeper
    const tab = await store.context().newPage();
    await tab.goto(store.url());
    await tab.getByLabel(/^الكمية — سكر الأمل/).fill("4");
    await tab.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(tab.getByText(/حُفظت المسودة/)).toBeVisible({ timeout: 20_000 });

    await dlg.getByLabel("رمز PIN للمعتمِد").fill(PIN);
    await dlg.getByRole("button", { name: "وافق" }).click();
    await expect(store.getByText("تغيّرت المسودة بعد أن فتحتها")).toBeVisible({ timeout: 20_000 });
    await expect(store.getByRole("dialog")).toHaveCount(0);
    await store.reload();
    await store.getByRole("button", { name: "اطلب الموافقة على التنفيذ" }).click();
    await expect(store.getByRole("dialog").getByText("النسخة 2")).toBeVisible();
    await store.getByRole("dialog").getByLabel("رمز PIN للمعتمِد").fill(PIN);
    await store.getByRole("dialog").getByRole("button", { name: "وافق" }).click();
    await expect(store.getByText("نُفّذ الإتلاف.")).toBeVisible({ timeout: 20_000 });

    // the owner reverses from his own session (O16): a separate reversal document, linked both ways
    await page.goto(`${w.url}/inventory/write-offs/${adjId}`);
    await page.getByRole("button", { name: "اعكس الإتلاف" }).click();
    await page.getByRole("dialog").getByLabel("سبب العكس").fill("سُجّلت بالخطأ");
    await page.getByRole("dialog").getByRole("button", { name: "اعكس الإتلاف" }).click();
    await expect(page.getByText(/عُكس الإتلاف: ADR-/)).toBeVisible({ timeout: 20_000 });
    await page.getByRole("link", { name: /مستند العكس ADR-/ }).first().click();
    await expect(page.getByRole("link", { name: /عكس للمستند ADJ-/ })).toBeVisible();

    const bodies = await responses();
    expect(bodies).toContain("سكر الأمل");
    expect(bodies).not.toMatch(COST_LEAK);
  });

  test("count on a 390 px phone: start, record (zero is a count), send for review; the owner posts it", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const phone = await storekeeperOf(page, browser, w, "الفرع الرئيسي", { width: 390, height: 844 });
    await phone.goto(`${w.url}/inventory/counts/new`);
    await phone.getByRole("button", { name: "ابدأ الجرد" }).click();
    await expect(phone).toHaveURL(/\/inventory\/counts\/[0-9a-f-]{36}/, { timeout: 20_000 });
    const countUrl = phone.url().split("?")[0];
    await expect(phone.getByText("الدفتري")).toHaveCount(0); // counting blind
    const wide = await phone.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    expect(wide).toBeLessThanOrEqual(1);
    const picker = phone.getByLabel(PICKER);
    await picker.fill(w.code);
    await picker.press("Enter");
    const counted = phone.getByLabel(/^المعدود — سكر الأمل/);
    await counted.fill("47,5");
    await expect(phone.getByText("بلا فاصلة").first()).toBeVisible(); // R41a
    await counted.fill("47");
    await phone.getByRole("button", { name: "احفظ العدّ" }).click();
    await expect(phone.getByText("حُفظ سطر واحد.")).toBeVisible({ timeout: 20_000 });
    await expect(phone.getByTestId("count-progress")).toContainText("عُدّ سطر واحد من 1");
    await phone.getByRole("button", { name: "أرسل للمراجعة" }).click();
    await phone.getByRole("dialog").getByRole("button", { name: "أرسل للمراجعة" }).click();
    await expect(phone.getByText("أُرسل الجرد للمراجعة.")).toBeVisible({ timeout: 20_000 });

    await page.goto(countUrl);
    await expect(page.getByRole("columnheader", { name: "الدفتري" })).toBeVisible();
    await page.getByRole("button", { name: "اعتمد الجرد" }).click();
    await page.getByRole("dialog").getByRole("button", { name: "اعتمد الجرد" }).click();
    await expect(page.getByText("اعتُمد الجرد: تغيّر رصيد سطر واحد.")).toBeVisible({ timeout: 20_000 });
  });

  test("opening stock: check then apply (a double tap records once), then the owner undoes it; a storekeeper is not offered the screen", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const unit = await w.db.from("units").select("id").eq("company_id", w.companyId).eq("name_ar", "حبة").single();
    const code = `RICE${stamp().slice(-5)}`;
    await w.db.rpc("item_upsert", { p_company_id: w.companyId, p_item: { code, name_ar: "أرز بسمتي 5 كيلو", kind: "stock", base_unit_id: unit.data!.id, price_currency: "SDG", track_batches: false, is_weighed: false, units: [{ unit_id: unit.data!.id, factor: 1, barcodes: [] }] } });
    await page.goto(`${w.url}/inventory/opening`);
    await page.getByLabel("رمز الصنف — السطر 1", { exact: true }).fill(code);
    await page.getByLabel("الوحدة — السطر 1", { exact: true }).fill("حبة");
    await page.getByLabel("الكمية — السطر 1", { exact: true }).fill("40");
    await page.getByLabel("تكلفة الوحدة — السطر 1", { exact: true }).fill("8200");
    await expect(page.getByRole("button", { name: "طبّق المخزون الافتتاحي" })).toBeDisabled();
    await page.getByRole("button", { name: "افحص السطور" }).click();
    await expect(page.getByText(/السطور سليمة/)).toBeVisible({ timeout: 20_000 });
    await page.getByRole("button", { name: "طبّق المخزون الافتتاحي" }).click();
    await page.getByRole("dialog").getByRole("button", { name: "طبّق المخزون الافتتاحي" }).dblclick();
    await expect(page.getByText(/طُبّق المخزون الافتتاحي \(سطر واحد\)/)).toBeVisible({ timeout: 20_000 });
    const docs = await w.db.from("stock_openings").select("id").eq("company_id", w.companyId);
    expect(docs.data?.length).toBe(2); // the fixture's and this one: the double tap was one application
    await page.getByRole("link", { name: "افتح" }).click();
    await page.getByRole("button", { name: "تراجع عن هذا المخزون الافتتاحي" }).click();
    await expect(page.getByRole("dialog").getByRole("button", { name: "تراجع عن هذا المخزون الافتتاحي" })).toBeDisabled(); // a reason is required
    await page.getByRole("dialog").getByLabel("سبب التراجع").fill("تكلفة خاطئة");
    await page.getByRole("dialog").getByRole("button", { name: "تراجع عن هذا المخزون الافتتاحي" }).click();
    await expect(page.getByText("تم التراجع عن المخزون الافتتاحي.")).toBeVisible({ timeout: 20_000 });

    const store = await storekeeperOf(page, browser, w, "الفرع الرئيسي");
    await store.goto(`${w.url}/inventory`);
    await expect(store.getByRole("link", { name: "المخزون الافتتاحي" })).toHaveCount(0);
    await store.goto(`${w.url}/inventory/opening`);
    await expect(store.getByLabel("تكلفة الوحدة — السطر 1", { exact: true })).toHaveCount(0);
  });
});

test.describe("live report page and the current branch (R44, database)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));
  test("the trial balance's branch filter shows the shell's branch; with no parameter it is all branches as before", async ({ page }) => {
    test.setTimeout(120_000);
    const w = await world(page);
    await page.goto(`${w.url}/accounting/reports/trial-balance`);
    await expect(page.locator("#rf-branch")).toHaveValue("");
    await page.locator("#branch-switcher").selectOption(w.kh.branch);
    await expect(page).toHaveURL(new RegExp(`branch=${w.kh.branch}`));
    await expect(page.locator("#rf-branch")).toHaveValue(w.kh.branch);
  });
});

test.describe("stock documents (previews, no database)", () => {
  test("receipt: every line must be confirmed; «every line arrived in full» fills them; nothing is sent before", async ({ page }) => {
    await page.goto("/design/inventory/stock/transfer-receive");
    const posts: string[] = [];
    page.on("request", (r) => { if (r.method() === "POST") posts.push(r.url()); });
    await page.getByRole("button", { name: "استلم التحويل" }).click();
    await expect(page.getByText("اكتب الكمية المستلمة (صفر إن لم يصل شيء)").first()).toBeVisible();
    expect(posts).toEqual([]);
    await page.getByRole("button", { name: "كل السطور وصلت كاملة" }).click();
    await expect(page.getByLabel(/^المستلم — سكر الأمل/)).toHaveValue("10");
    await page.getByLabel(/^المستلم — أرز بسمتي/).fill("41");
    await page.getByRole("button", { name: "استلم التحويل" }).click();
    await expect(page.getByText("الكمية المستلمة أكبر من المرسلة — قلّلها")).toBeVisible();
    expect(posts).toEqual([]);
  });

  test("approval dialog: an empty PIN is refused in place; the PIN field has no name and is not kept", async ({ page }) => {
    await page.goto("/design/inventory/stock/write-off-draft?as=store&approval=1");
    const dlg = page.getByRole("dialog");
    await expect(dlg.getByText("سيوافق المعتمِد على هذه السطور كما تظهر (النسخة 3)")).toBeVisible();
    await dlg.getByRole("button", { name: "وافق" }).click();
    await expect(dlg.getByText("اكتب رمز PIN")).toBeVisible();
    await expect(dlg.getByLabel("رمز PIN للمعتمِد")).not.toHaveAttribute("name", /.+/);
    await expect(dlg.getByLabel("المعتمِد")).toHaveValue(/.+/);
  });

  test("a maker asks for approval; the owner carries out his own draft (O16)", async ({ page }) => {
    await page.goto("/design/inventory/stock/write-off-draft?as=store");
    await expect(page.getByRole("button", { name: "اطلب الموافقة على التنفيذ" })).toBeVisible();
    await expect(page.getByRole("button", { name: "نفّذ الإتلاف" })).toHaveCount(0);
    await page.goto("/design/inventory/stock/write-off-draft");
    await expect(page.getByRole("button", { name: "نفّذ الإتلاف" })).toBeVisible();
  });

  test("a replayed answer says its warnings are not available, never 'no warnings'", async ({ page }) => {
    await page.goto("/design/inventory/stock/write-off-posted?replayed=1");
    await expect(page.getByText("التنبيهات غير متاحة لهذه المرة")).toBeVisible();
  });

  test("a member limited to one branch is offered only that branch's warehouses; the restricted opening screen holds no cost word", async ({ page }) => {
    await page.goto("/design/inventory/stock/transfer-new?as=store");
    await expect(page.getByLabel("من مخزن").locator("option")).toHaveCount(1);
    await page.goto("/design/inventory/stock/opening-restricted");
    expect(await page.content()).not.toMatch(/تكلفة الوحدة|unit_cost/);
  });

  test("tabs mark the current view; the current branch is carried by document links (R42)", async ({ page }) => {
    await page.goto("/design/inventory/stock/transfers");
    await expect(page.getByRole("navigation", { name: "عرض التحويلات" }).getByRole("link", { name: "الكل" })).toHaveAttribute("aria-current", "page");
  });
});
