import { readFile } from "node:fs/promises";
import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page, Response } from "@playwright/test";
import { cutBoxes } from "./box-checks";

import { SUPABASE_URL, dbSkipReason, probeSupabase, readBody, joinByInvite } from "./support";
import { clickHydrated, hydrated } from "./hydration";
import { openOptions, pickOption, selectField } from "./search-select";
import { expectNotice } from "./notice";

// T003 Task 9b: the stock document screens. DB-backed flows (CI, local Supabase, E2E_REQUIRE_SUPABASE=1) and preview flows (no DB).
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

test.describe("stock documents with the database", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("transfer between branches with two accounts: the owner sends, a storekeeper limited to the other branch receives short, the shortage is approved by the owner's PIN (wrong PIN first); the storekeeper never receives cost", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const store = await storekeeperOf(page, browser, w, "فرع الخرطوم");
    const responses = capture(store);

    // the owner: a transfer from the main warehouse to Khartoum, saved then sent
    await page.goto(`${w.url}/inventory/transfers/new?branch=${w.main.branch}`);
    await expect(selectField(page, "من مخزن")).toHaveValue(/— الفرع الرئيسي$/); // the current branch is the default (R42)
    // CI round 2: a choice made on the server-rendered select before React hydrated it was put back to «—» by hydration (the controlled
    // value), and «احفظ المسودة» stayed off: choose once React holds the field, and check the choice stuck
    const to = selectField(page, "إلى مخزن");
    await hydrated(to);
    await pickOption(to, "فرع الخرطوم"); // Khartoum's one warehouse («… — فرع الخرطوم»)
    await expect(to).toHaveValue(/— فرع الخرطوم$/);
    await addLine(page, w.code, "10");
    await page.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(page).toHaveURL(/\/inventory\/transfers\/[0-9a-f-]{36}/, { timeout: 20_000 });
    const transferUrl = page.url().split("?")[0];
    await page.getByRole("button", { name: "أرسل التحويل" }).click();
    await page.getByRole("dialog").getByRole("button", { name: "أرسل التحويل" }).click();
    await expectNotice(page, "success", "أُرسل التحويل وهو الآن في الطريق.", { timeout: 20_000 });
    // the next step is there without opening the page again (T014, defect 8): the owner may receive it himself
    await expect(page.getByRole("button", { name: "استلم التحويل" })).toBeVisible({ timeout: 20_000 });
    await expect(page.getByRole("button", { name: "أرسل التحويل" })).toHaveCount(0);

    // the storekeeper sees only Khartoum's warehouse for a new document, and the incoming transfer
    await store.goto(`${w.url}/inventory/transfers/new`);
    await expect((await openOptions(selectField(store, "من مخزن"))).getByRole("option")).toHaveCount(1);
    await store.keyboard.press("Escape");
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
    await expect(dlg.getByText(/^رمز PIN غير صحيح، أو لم يضبط هذا المعتمِد رمزه بعد/)).toBeVisible({ timeout: 20_000 });
    await expect(dlg.getByLabel("رمز PIN للمعتمِد")).toHaveValue(""); // never kept after a refusal
    expect(store.url()).not.toContain("0000");
    await dlg.getByLabel("رمز PIN للمعتمِد").fill(PIN);
    await dlg.getByRole("button", { name: "وافق" }).click();
    await expect(store.getByText(/استُلم التحويل وسُجّل النقص/)).toBeVisible({ timeout: 20_000 });
    expect(store.url()).not.toContain(PIN);
    await store.reload();
    await expect(store.getByText("مُستلم").first()).toBeVisible();
    await expect(store.getByText("وافق على النقص", { exact: true })).toBeVisible();

    const bodies = await responses();
    expect(bodies.length).toBeGreaterThan(1000);
    expect(bodies).toContain("سكر الأمل"); // the capture really read the pages (Arabic decoded)
    expect(bodies).not.toMatch(COST_LEAK);
    // a random id may hold the same four digits; the ids themselves are taken out, everything else is searched
    expect(bodies.replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g, "")).not.toContain(PIN);
  });

  test("write-off: the storekeeper's draft needs another approver; a token for a version that changed is refused and asked again; the owner then reverses it from his own session", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const store = await storekeeperOf(page, browser, w, "الفرع الرئيسي");
    const responses = capture(store);
    await store.goto(`${w.url}/inventory/write-offs/new`);
    await hydrated(store.getByLabel("السبب")); // the same hydration race as the transfer's «إلى مخزن» (CI round 2)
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
    await expectNotice(store, "success", "نُفّذ الإتلاف.", { timeout: 20_000 });
    // the reversal is offered at once, without opening the page again (T014, defect 32)
    await expect(store.getByRole("button", { name: "اعكس الإتلاف" })).toBeEnabled({ timeout: 20_000 });

    // the owner reverses from his own session (O16): a separate reversal document, linked both ways
    await page.goto(`${w.url}/inventory/write-offs/${adjId}`);
    await page.getByRole("button", { name: "اعكس الإتلاف" }).click();
    await page.getByRole("dialog").getByLabel("سبب العكس").fill("سُجّلت بالخطأ");
    await page.getByRole("dialog").getByRole("button", { name: "اعكس الإتلاف" }).click();
    await expectNotice(page, "success", /عُكس الإتلاف: ADR-/, { timeout: 20_000 });
    await expect(page.getByRole("button", { name: "اعكس الإتلاف" })).toHaveCount(0, { timeout: 20_000 });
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
    const responses = capture(phone);
    await phone.goto(`${w.url}/inventory/counts/new`);
    await phone.getByRole("button", { name: "ابدأ الجرد" }).click();
    await expect(phone).toHaveURL(/\/inventory\/counts\/[0-9a-f-]{36}/, { timeout: 20_000 });
    const countUrl = phone.url().split("?")[0];
    // counting blind: wait for the sheet itself, then no book column (exact names: the blind hint «الأرصدة الدفترية…» is not one)
    await expect(phone.getByTestId("count-progress")).toBeVisible({ timeout: 20_000 });
    await expect(phone.getByText(/الأرصدة الدفترية تظهر بعد إرسال الجرد/)).toBeVisible();
    for (const name of ["الدفتري", "الرصيد بعد الاعتماد", "تحرّك بعد العدّ", "الدفتري عند البدء", "الفرق عند الاعتماد"]) {
      await expect(phone.getByRole("columnheader", { name, exact: true })).toHaveCount(0);
    }
    const wide = await phone.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    expect(wide).toBeLessThanOrEqual(1);
    const picker = phone.getByRole("combobox", { name: PICKER });
    await picker.fill(w.code);
    await picker.press("Enter");
    const counted = phone.getByLabel(/^المعدود — سكر الأمل/);
    await counted.fill("47,5");
    await expect(phone.getByText("بلا فاصلة").first()).toBeVisible(); // R41a
    await counted.fill("47");
    await phone.getByRole("button", { name: "احفظ العدّ" }).click();
    await expect(phone.getByText("حُفظ سطر واحد.")).toBeVisible({ timeout: 20_000 });
    await expect(phone.getByTestId("count-progress")).toContainText("عُدّ سطر واحد من 1", { timeout: 20_000 }); // after the re-read
    await phone.getByRole("button", { name: "أرسل للمراجعة" }).click();
    await phone.getByRole("dialog").getByRole("button", { name: "أرسل للمراجعة" }).click();
    await expect(phone.getByText("أُرسل الجرد للمراجعة.")).toBeVisible({ timeout: 20_000 });
    const bodies = await responses();
    expect(bodies).toContain("سكر الأمل");
    expect(bodies).not.toMatch(COST_LEAK);

    await page.goto(countUrl);
    // the review shows the balance the post leaves and the difference that will be posted (I-5), re-read when it opens
    await expect(page.getByRole("columnheader", { name: "الرصيد بعد الاعتماد" })).toBeVisible();
    await expect(page.getByRole("columnheader", { name: "الفرق عند الاعتماد" })).toBeVisible();
    await page.getByRole("button", { name: "اعتمد الجرد" }).click();
    await page.getByRole("dialog").getByRole("button", { name: "اعتمد الجرد" }).click();
    await expectNotice(page, "success", "اعتُمد الجرد: تغيّر رصيد سطر واحد.", { timeout: 20_000 });
    await expect(page.getByRole("button", { name: "اعتمد الجرد" })).toHaveCount(0, { timeout: 20_000 });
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
    await page.getByRole("link", { name: "افتح المستند", exact: true }).click();
    await page.getByRole("button", { name: "تراجع عن هذا المخزون الافتتاحي" }).click();
    await expect(page.getByRole("dialog").getByRole("button", { name: "تراجع عن هذا المخزون الافتتاحي" })).toBeDisabled(); // a reason is required
    await page.getByRole("dialog").getByLabel("سبب التراجع").fill("تكلفة خاطئة");
    await page.getByRole("dialog").getByRole("button", { name: "تراجع عن هذا المخزون الافتتاحي" }).click();
    await expectNotice(page, "success", "تم التراجع عن المخزون الافتتاحي.", { timeout: 20_000 });
    await expect(page.getByRole("button", { name: "تراجع عن هذا المخزون الافتتاحي" })).toHaveCount(0, { timeout: 20_000 });

    const store = await storekeeperOf(page, browser, w, "الفرع الرئيسي");
    await store.goto(`${w.url}/inventory`);
    await expect(store.getByRole("link", { name: "المخزون الافتتاحي" })).toHaveCount(0);
    await store.goto(`${w.url}/inventory/opening`);
    await expect(store.getByLabel("تكلفة الوحدة — السطر 1", { exact: true })).toHaveCount(0);
  });
});

test.describe("inventory reports, settings and effective permissions (T003 9c, database)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("the owner reads balances and the valuation (the server's total) and downloads the CSV; a storekeeper of another branch gets no valuation, no cost anywhere, and can send to the main branch (O21)", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    // balances: the item's 50 pieces in the main warehouse
    await page.goto(`${w.url}/inventory/reports/balances`);
    const row = page.getByRole("row").filter({ has: page.getByText(w.code, { exact: true }) });
    await expect(row).toHaveCount(1, { timeout: 20_000 });
    await expect(row.getByRole("cell", { name: "50 حبة", exact: true }).first()).toBeVisible();
    const download = page.waitForEvent("download");
    await page.getByRole("link", { name: "نزّل Excel (CSV)" }).click();
    const file = await download;
    expect(file.suggestedFilename()).toMatch(/^inventory-balances-\d{4}-\d{2}-\d{2}\.csv$/);
    const text = (await readFile((await file.path())!)).toString("utf8");
    expect(text.charCodeAt(0)).toBe(0xfeff);
    expect(text.split("\r\n").filter((l) => l.startsWith(`${w.code},`))).toHaveLength(1);
    // valuation: 50 x 7350.25 = 367,512.50, the row and the server's total
    await page.goto(`${w.url}/inventory/reports/valuation`);
    await expect(page.locator("bdi.mz-amount").filter({ hasText: /^SDG367,512\.50$/ })).toHaveCount(2, { timeout: 20_000 });

    const store = await storekeeperOf(page, browser, w, "فرع الخرطوم");
    const responses = capture(store);
    await store.goto(`${w.url}/inventory/reports`);
    await expect(store.getByRole("link", { name: "أرصدة المخزون", exact: true })).toBeVisible({ timeout: 20_000 });
    await expect(store.getByRole("link", { name: "تقييم المخزون بالتكلفة", exact: true })).toHaveCount(0);
    await store.goto(`${w.url}/inventory/reports/valuation`);
    await expect(store.getByRole("note", { name: "تقييم المخزون" })).toBeVisible();
    await expect(store.getByRole("link", { name: "نزّل Excel (CSV)" })).toHaveCount(0);
    // I1: his one branch, the same in the shell and in the report's scope
    await store.goto(`${w.url}/inventory/reports/balances`);
    await expect(store.locator("#branch-switcher")).toHaveValue(w.kh.branch, { timeout: 20_000 });
    await expect(store.getByTestId("report-scope")).toHaveText("فرع الخرطوم", { timeout: 20_000 });
    await store.goto(`${w.url}/inventory/reports/write-offs`);
    await expect(store.getByRole("heading", { name: "الإتلاف", exact: true })).toBeVisible();
    await expect(store.getByRole("columnheader", { name: "القيمة", exact: true })).toHaveCount(0);
    // O21: the Khartoum storekeeper chooses the main branch's warehouse as a destination
    const main = (await w.db.from("warehouses").select("name_ar").eq("id", w.main.warehouse).single()).data as { name_ar: string };
    await store.goto(`${w.url}/inventory/transfers/new`);
    await expect(selectField(store, "إلى مخزن")).toBeEnabled({ timeout: 20_000 });
    await expect((await openOptions(selectField(store, "إلى مخزن"))).getByRole("option", { name: `${main.name_ar} — الفرع الرئيسي`, exact: true })).toHaveCount(1, { timeout: 20_000 });
    await store.keyboard.press("Escape");
    await expect(store.getByText("التحويل إلى فرع آخر يحتاج من يعمل على الفرعين")).toHaveCount(0);
    expect(await responses()).not.toMatch(COST_LEAK);
    expect(await responses()).not.toMatch(/367,?512/);
  });

  test("the owner grants cost to storekeepers in the inventory settings: the storekeeper's menus follow his EFFECTIVE permissions (the valuation appears); negative stock is switched off", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const store = await storekeeperOf(page, browser, w, "الفرع الرئيسي");
    await store.goto(`${w.url}/inventory/reports`);
    await expect(store.getByRole("link", { name: "أرصدة المخزون", exact: true })).toBeVisible({ timeout: 20_000 });
    await expect(store.getByRole("link", { name: "تقييم المخزون بالتكلفة", exact: true })).toHaveCount(0);
    await page.goto(`${w.url}/settings/inventory`);
    const cell = page.getByRole("checkbox", { name: "رؤية التكلفة — أمين مخزن", exact: true });
    await expect(cell).not.toBeChecked({ timeout: 20_000 });
    // click (never check()/uncheck(): the control settles to the server's answer), then the status sentence, then the state
    await cell.click();
    await expectNotice(page, "success", /مُنحت «رؤية التكلفة» لدور أمين مخزن\./, { timeout: 20_000 });
    // the server-settled state, not the optimistic one: read the page again (N-1)
    await page.reload();
    await expect(cell).toBeChecked({ timeout: 20_000 });
    const neg = page.getByRole("switch", { name: "السماح بالرصيد السالب" });
    // O37 (N5, migration 20270113000001): a new company starts with negative stock NOT allowed; the owner allows it, then switches it off again
    await expect(neg).not.toBeChecked();
    await expect(neg).toBeEnabled();
    await neg.click();   // by role: the switch itself (its accessible name is the label)
    await expectNotice(page, "success", /صار الرصيد السالب مسموحاً\./, { timeout: 20_000 });
    await page.reload();
    await expect(neg).toBeChecked({ timeout: 20_000 });
    await neg.click();
    await expectNotice(page, "success", /صار الرصيد السالب غير مسموح\./, { timeout: 20_000 });
    await page.reload();
    await expect(neg).not.toBeChecked({ timeout: 20_000 });
    // the storekeeper's shell reads my_effective_permissions: the valuation is offered now
    await store.goto(`${w.url}/inventory/reports`);
    await expect(store.getByRole("link", { name: "تقييم المخزون بالتكلفة", exact: true })).toBeVisible({ timeout: 20_000 });
    // he reads the settings but changes nothing: no roles table, the switch is off and disabled
    await store.goto(`${w.url}/settings/inventory`);
    await expect(store.getByRole("note", { name: "الصلاحيات حسب الدور" })).toBeVisible({ timeout: 20_000 });
    await expect(store.getByRole("switch", { name: "السماح بالرصيد السالب" })).toBeDisabled();
    await expect(store.getByRole("switch", { name: "السماح بالرصيد السالب" })).not.toBeChecked();
  });
});

test.describe("an override that REMOVES a permission (T003 9c fix round 1, database)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));
  test("the owner revokes cost from branch managers: the manager's valuation link disappears, the page is restricted and the CSV route refuses", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const mgr = await storekeeperOf(page, browser, w, "الفرع الرئيسي", undefined, "branch_manager");
    await mgr.goto(`${w.url}/inventory/reports`);
    await expect(mgr.getByRole("link", { name: "تقييم المخزون بالتكلفة", exact: true })).toBeVisible({ timeout: 20_000 });
    await page.goto(`${w.url}/settings/inventory`);
    const cell = page.getByRole("checkbox", { name: "رؤية التكلفة — مدير فرع", exact: true });
    await expect(cell).toBeChecked({ timeout: 20_000 });
    await cell.click();
    await expectNotice(page, "success", /سُحبت «رؤية التكلفة» من دور مدير فرع\./, { timeout: 20_000 });
    await page.reload();
    await expect(cell).not.toBeChecked({ timeout: 20_000 });
    // the manager's shell reads his effective permissions again: no valuation in the menu, the page is restricted, the export refused
    await mgr.goto(`${w.url}/inventory/reports`);
    await expect(mgr.getByRole("link", { name: "أرصدة المخزون", exact: true })).toBeVisible({ timeout: 20_000 });
    await expect(mgr.getByRole("link", { name: "تقييم المخزون بالتكلفة", exact: true })).toHaveCount(0);
    await mgr.goto(`${w.url}/inventory/reports/valuation`);
    await expect(mgr.getByRole("note", { name: "تقييم المخزون" })).toBeVisible({ timeout: 20_000 });
    const res = await mgr.request.get(`${new URL(w.url).origin}/api/inventory/reports/valuation?company=${w.companyId}&format=csv`);
    expect(res.status()).toBe(403);
    expect(await res.json()).toMatchObject({ code: "INSUFFICIENT_PERMISSION", detail: { code: "cost_restricted" } });
  });
});

test.describe("live report page and the current branch (R44, database)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));
  test("the trial balance's branch filter shows the shell's branch; with no parameter it is all branches as before", async ({ page }) => {
    test.setTimeout(120_000);
    const w = await world(page);
    await page.goto(`${w.url}/accounting/reports/trial-balance`);
    // the shown page's filter: after the switch Next may keep the previous rendering alive but hidden (cacheComponents / Activity), with
    // its own hidden #rf-branch (CI on PR #31): the visible one is the page shown
    // (the report's branch is a searchable select: a role locator only sees the shown page's field, and it shows the branch's name)
    const reportBranch = page.locator("form").getByRole("combobox", { name: "الفرع", exact: true });
    await expect(reportBranch).toHaveValue("");
    await page.locator("#branch-switcher").selectOption(w.kh.branch);
    await expect(page).toHaveURL(new RegExp(`branch=${w.kh.branch}`));
    await expect(reportBranch).toHaveValue("فرع الخرطوم");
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

  test("a member limited to one branch is offered the other branches' warehouses (O21, migration 12) and no 'needs both branches' notice; the restricted opening screen holds no cost word", async ({ page }) => {
    await page.goto("/design/inventory/stock/transfer-new?as=store");
    await expect((await openOptions(selectField(page, "إلى مخزن"))).getByRole("option", { name: "المخزن الرئيسي — الفرع الرئيسي", exact: true })).toHaveCount(1);
    await page.keyboard.press("Escape");
    await expect(page.getByText("التحويل إلى فرع آخر يحتاج من يعمل على الفرعين")).toHaveCount(0);
    await page.goto("/design/inventory/stock/transfer-new");
    await expect(page.getByText("التحويل إلى فرع آخر يحتاج من يعمل على الفرعين")).toHaveCount(0);
    await page.goto("/design/inventory/stock/opening-restricted");
    expect(await page.content()).not.toMatch(/تكلفة الوحدة|unit_cost/);
  });

  test("tabs mark the current view and carry the current branch (R42)", async ({ page }) => {
    const B2 = "22222222-2222-4222-8222-222222222222";
    await page.goto(`/design/inventory/stock/transfers?branch=${B2}`);
    const tabs = page.getByRole("navigation", { name: "عرض التحويلات" });
    await expect(tabs.getByRole("link", { name: "الكل" })).toHaveAttribute("aria-current", "page");
    await expect(tabs.getByRole("link", { name: "واردة" })).toHaveAttribute("href", new RegExp(`tab=incoming&branch=${B2}$`));
    await expect(page.getByRole("link", { name: "TRF-MAIN-14" })).toHaveAttribute("href", new RegExp(`branch=${B2}$`));
  });

  test("a draft with unsaved edits cannot be sent or carried out until it is saved (I-1)", async ({ page }) => {
    await page.goto("/design/inventory/stock/transfer-draft");
    await expect(page.getByRole("button", { name: "أرسل التحويل" })).toBeEnabled();
    await page.getByLabel(/^الكمية — سكر الأمل/).fill("5");
    await expect(page.getByRole("button", { name: "أرسل التحويل" })).toBeDisabled();
    await expect(page.getByText("احفظ التعديلات أولاً").first()).toBeVisible();
    await page.getByLabel(/^الكمية — سكر الأمل/).fill("10");
    await expect(page.getByRole("button", { name: "أرسل التحويل" })).toBeEnabled();
    await page.goto("/design/inventory/stock/write-off-draft");
    await page.getByLabel(/^ملاحظة — زيت فول/).fill("ملاحظة جديدة");
    await expect(page.getByRole("button", { name: "نفّذ الإتلاف" })).toBeDisabled();
  });

  test("count: a line typed while a save is in flight is kept and still marked unsaved after the save (N-2)", async ({ page }) => {
    // ?slowSave=1: the preview's save answers «saved» after 3 s, like a slow line
    await page.goto("/design/inventory/stock/count-sheet?slowSave=1");
    await expect(page.getByTestId("count-progress")).toBeVisible();
    await page.getByRole("button", { name: "احفظ العدّ" }).click();
    await page.getByLabel(/^المعدود — دقيق 25 كيلو/).fill("4");
    await expect(page.getByText("حُفظ سطر واحد.")).toBeVisible({ timeout: 10_000 });
    await expect(page.getByLabel(/^المعدود — دقيق 25 كيلو/)).toHaveValue("4");
    await expect(page.getByText("سطر واحد لم يُحفظ بعد")).toBeVisible();
  });

  test("count post: when the balances cannot be re-read now, the dialog says so instead of opening silently (m-g)", async ({ page }) => {
    // the preview has no session: the re-check fails, like a dropped line
    await page.goto("/design/inventory/stock/count-review");
    await clickHydrated(page.getByRole("button", { name: "اعتمد الجرد" }));
    await expect(page.getByRole("dialog").getByText("تعذّر التحقق من الأرصدة الآن — ما يُعتمد يُحسب عند الاعتماد.")).toBeVisible();
  });

  // I-A: a read after a change elsewhere must show what the server holds. The preview's next read sees the other session's save
  // once the cookie mz-preview-changed is set; router.refresh() keeps client state, so the editor must follow the read.
  const savedElsewhere = (page: Page) => page.context().addCookies([{ name: "mz-preview-changed", value: "1", url: page.url() }]);

  test("transfer send refused because another session saved the draft: the editor shows the saved lines and send is offered again (I-A)", async ({ page }) => {
    await page.goto("/design/inventory/stock/transfer-draft?sendStale=1");
    await expect(page.getByLabel(/^الكمية — سكر الأمل/)).toHaveValue("10");
    await savedElsewhere(page);
    await page.getByRole("button", { name: "أرسل التحويل" }).click();
    await page.getByRole("dialog").getByRole("button", { name: "أرسل التحويل" }).click();
    await expect(page.getByText(/تغيّرت المسودة بعد أن فتحتها \(حُفظت من جلسة أخرى\)/)).toBeVisible();
    await expect(page.getByLabel(/^الكمية — سكر الأمل/)).toHaveValue("7");
    await expect(page.getByText("احفظ التعديلات أولاً")).toHaveCount(0);
    await expect(page.getByRole("button", { name: "أرسل التحويل" })).toBeEnabled();
  });

  test("a transfer draft re-read after a save elsewhere while I had unsaved edits: the saved lines are shown and the discarded edits are named (I-A)", async ({ page }) => {
    await page.goto("/design/inventory/stock/transfer-draft?refresh=1");
    await page.getByLabel(/^الكمية — سكر الأمل/).fill("5");
    await expect(page.getByText("احفظ التعديلات أولاً").first()).toBeVisible();
    await savedElsewhere(page);
    await page.getByRole("button", { name: "حدّث الصفحة (معاينة)" }).click();
    await expect(page.getByLabel(/^الكمية — سكر الأمل/)).toHaveValue("7");
    await expect(page.getByText(/أُهملت تعديلاتك غير المحفوظة/)).toBeVisible();
    await expect(page.getByRole("button", { name: "أرسل التحويل" })).toBeEnabled();
  });

  test("a write-off draft re-read at a new version shows that version's lines, and names discarded edits (I-A, the «version changed» path)", async ({ page }) => {
    await page.goto("/design/inventory/stock/write-off-draft?refresh=1");
    await expect(page.getByLabel(/^الكمية — لبن بودرة/)).toHaveValue("6");
    await page.getByLabel(/^الكمية — لبن بودرة/).fill("9");
    await savedElsewhere(page);
    await page.getByRole("button", { name: "حدّث الصفحة (معاينة)" }).click();
    await expect(page.getByLabel(/^الكمية — لبن بودرة/)).toHaveValue("4");
    await expect(page.getByText(/أُهملت تعديلاتك غير المحفوظة/)).toBeVisible();
  });

  // R3-1 and round 3's minors 1–2: my own save re-reads the draft at its new version, and the keyed editor starts again from it.
  // ?saveOk=1: the preview's save answers «saved» after 3 s; with the cookie set, the re-read is the version that save made.
  const versionFact = (page: Page) => page.locator("dl div:has(> dt:text-is('النسخة')) > dd");
  const savedNotice = (page: Page) => page.getByRole("status").filter({ hasText: /^حُفظت المسودة ADJ-|^حُفظت المسودة TRF-/ });

  test("write-off: my own save's confirmation stays after the re-read remounts the editor; entry waits while the save is in flight; the picker has focus again (R3-1)", async ({ page }) => {
    await page.goto("/design/inventory/stock/write-off-draft?saveOk=1");
    const milk = page.getByLabel(/^الكمية — لبن بودرة/);
    await expect(milk).toHaveValue("6");
    await milk.fill("4");
    await savedElsewhere(page); // the next read is version 4 with milk 4: what this save stores
    await page.getByRole("button", { name: "احفظ المسودة" }).click();
    // minor 2: nothing typed now could be dropped by the re-read
    await expect(page.getByRole("button", { name: "يحفظ…" })).toBeDisabled();
    await expect(milk).toBeDisabled();
    await expect(page.getByRole("combobox", { name: PICKER })).toBeDisabled();
    await expect(versionFact(page)).toHaveText("4", { timeout: 10_000 });
    // the editor was remounted at version 4: the confirmation is still there, once, and no edits are named discarded
    await expect(savedNotice(page)).toHaveCount(1);
    await expect(savedNotice(page)).toBeVisible();
    await expect(page.getByText(/أُهملت تعديلاتك غير المحفوظة/)).toHaveCount(0);
    await expect(milk).toBeEnabled();
    // minor 1: the next scan lands in the picker
    await expect(page.getByRole("combobox", { name: PICKER })).toBeFocused();
    await page.waitForTimeout(1500);
    await expect(savedNotice(page)).toBeVisible();
    // the next edit ends it
    await page.getByLabel(/^ملاحظة — زيت فول/).fill("ملاحظة جديدة");
    await expect(savedNotice(page)).toHaveCount(0);
  });

  test("transfer: my own save's confirmation stays after the re-read (a new updatedAt) remounts the editor, send is offered again and the picker has focus (R3-1)", async ({ page }) => {
    await page.goto("/design/inventory/stock/transfer-draft?saveOk=1");
    const sugar = page.getByLabel(/^الكمية — سكر الأمل/);
    await sugar.fill("7");
    await expect(page.getByRole("button", { name: "أرسل التحويل" })).toBeDisabled();
    await savedElsewhere(page); // the next read is what this save stores (sugar 7, a later updatedAt)
    await page.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(sugar).toBeDisabled();
    await expect(page.getByRole("button", { name: "أرسل التحويل" })).toBeEnabled({ timeout: 10_000 });
    await expect(savedNotice(page)).toBeVisible();
    await expect(sugar).toHaveValue("7");
    await expect(page.getByRole("combobox", { name: PICKER })).toBeFocused();
    await expect(page.getByText(/أُهملت تعديلاتك غير المحفوظة/)).toHaveCount(0);
    await page.waitForTimeout(1500);
    await expect(savedNotice(page)).toBeVisible();
  });

  test("a re-read that brings another session's save ends my earlier confirmation and never shows one (R3-1)", async ({ page }) => {
    await page.goto("/design/inventory/stock/write-off-draft?saveOk=1&refresh=1");
    await clickHydrated(page.getByRole("button", { name: "احفظ المسودة" })); // nothing changed: the stored version stays 3
    await expect(savedNotice(page)).toBeVisible({ timeout: 10_000 });
    await expect(versionFact(page)).toHaveText("3");
    await savedElsewhere(page);
    await page.getByRole("button", { name: "حدّث الصفحة (معاينة)" }).click();
    await expect(versionFact(page)).toHaveText("4");
    await expect(page.getByLabel(/^الكمية — لبن بودرة/)).toHaveValue("4");
    await expect(savedNotice(page)).toHaveCount(0);
    await expect(page.getByText(/أُهملت تعديلاتك غير المحفوظة/)).toHaveCount(0);
  });

  test("a quantity typed with a leading zero («04») and saved: the re-read («4») is my save, so the confirmation stays and nothing is named discarded (I4-1)", async ({ page }) => {
    await page.goto("/design/inventory/stock/write-off-draft?saveOk=1");
    await page.getByLabel(/^الكمية — لبن بودرة/).fill("04");
    await savedElsewhere(page); // the re-read is version 4 with milk 4: what «04» is stored as
    await page.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(versionFact(page)).toHaveText("4", { timeout: 10_000 });
    await expect(savedNotice(page)).toBeVisible();
    await expect(page.getByText(/أُهملت تعديلاتك غير المحفوظة/)).toHaveCount(0);
  });

  test("my own save's confirmation is in view afterwards; with a fine pointer the picker has focus (M4-1, desktop 1280×720)", async ({ page }) => {
    await page.setViewportSize({ width: 1280, height: 720 });
    await page.goto("/design/inventory/stock/write-off-draft?saveOk=1");
    await page.getByLabel(/^الكمية — لبن بودرة/).fill("4");
    await savedElsewhere(page);
    await page.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(versionFact(page)).toHaveText("4", { timeout: 10_000 });
    await expect(savedNotice(page)).toBeInViewport();
    await expect(page.getByRole("combobox", { name: PICKER })).toBeFocused();
  });

  test("on a phone the confirmation is in view and takes focus; the picker does not (no keyboard pops up) (M4-1, 390×844 touch)", async ({ browser }) => {
    const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
    const page = await ctx.newPage();
    await page.goto("/design/inventory/stock/write-off-draft?saveOk=1");
    await page.getByLabel(/^الكمية — لبن بودرة/).fill("4");
    await ctx.addCookies([{ name: "mz-preview-changed", value: "1", url: page.url() }]);
    await page.getByRole("button", { name: "احفظ المسودة" }).tap();
    await expect(versionFact(page)).toHaveText("4", { timeout: 10_000 });
    await expect(savedNotice(page)).toBeInViewport();
    await expect(savedNotice(page)).toBeFocused();
    await expect(page.getByRole("combobox", { name: PICKER })).not.toBeFocused();
    await ctx.close();
  });

  test("a re-read that never answers: entry is released after the stall, the confirmation stays and the page says it could not refresh, with a reload (M4-2)", async ({ page }) => {
    // ?stallMs=1500: the preview's stall comes after 1.5 s instead of 60 s
    await page.goto("/design/inventory/stock/write-off-draft?saveOk=1&stallMs=1500");
    const milk = page.getByLabel(/^الكمية — لبن بودرة/);
    await milk.fill("4");
    // every re-read (RSC request) hangs from now on
    await page.route("**/*", (r) => { if (r.request().headers()["rsc"]) return; return r.fallback(); });
    await page.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(milk).toBeDisabled();
    await expect(savedNotice(page)).toBeVisible({ timeout: 10_000 });
    await expect(page.getByText(/تعذّر تحديث الصفحة بعد الحفظ/)).toBeVisible({ timeout: 10_000 });
    await expect(page.getByRole("button", { name: "أعد تحميل الصفحة" })).toBeVisible();
    await expect(milk).toBeEnabled();
    await expect(page.getByRole("button", { name: "احفظ المسودة" })).toBeEnabled();
    await expect(savedNotice(page)).toBeVisible();
  });

  test("opening card from 1024: every box stays inside its column, «×» heads the card away from the calendar button, an error row is tinted as one (round 3 minors 3–4)", async ({ browser }) => {
    for (const width of [1024, 1100, 1279, 1366]) {
      const ctx = await browser.newContext({ viewport: { width, height: 900 } });
      const page = await ctx.newPage();
      await page.goto("/design/inventory/stock/opening?state=errors");
      await expect(page.locator(".mz-table--edit tbody tr.is-bad").first()).toBeVisible();
      await page.evaluate(() => document.fonts.ready);
      const rows = await page.locator(".mz-table--edit tbody tr:not(.mz-table__error)").evaluateAll((trs) => trs.map((tr) => {
        const cells = [...tr.children] as HTMLElement[];
        const box = (e: Element) => e.getBoundingClientRect();
        const over = cells.flatMap((td) => [...td.children].map((c) => {
          const a = box(td); const b = box(c);
          return Math.max(0, Math.round(a.left - b.left), Math.round(b.right - a.right));
        }));
        const date = cells.find((c) => c.classList.contains("mz-col--date"))!;
        const remove = cells.find((c) => c.classList.contains("mz-actions-cell"))!;
        const transparent = (c: Element) => ["rgba(0, 0, 0, 0)", "transparent"].includes(getComputedStyle(c).backgroundColor);
        return {
          over: Math.max(...over),
          removeAboveDate: box(remove).bottom <= box(date).top,
          bad: tr.classList.contains("is-bad"),
          rowTinted: !transparent(tr),
          cellsTinted: cells.filter((c) => !transparent(c)).length,
        };
      }));
      for (const r of rows) {
        expect(r.over, `a box pokes out of its column at ${width}px`).toBe(0);
        expect(r.removeAboveDate, `«×» sits next to the date at ${width}px`).toBe(true);
        if (r.bad) expect({ row: r.rowTinted, cells: r.cellsTinted }, `error tint at ${width}px`).toEqual({ row: true, cells: 0 });
      }
      await ctx.close();
    }
  });

  test("count: «send for review» and «cancel the count» wait while a save is in flight (minor 2)", async ({ page }) => {
    await page.goto("/design/inventory/stock/count-sheet?slowSave=1");
    await expect(page.getByTestId("count-progress")).toBeVisible();
    await page.getByRole("button", { name: "احفظ العدّ" }).click();
    await expect(page.getByRole("button", { name: "أرسل للمراجعة" })).toBeDisabled();
    await expect(page.getByRole("button", { name: "ألغِ الجرد" })).toBeDisabled();
    await expect(page.getByText("حُفظ سطر واحد.")).toBeVisible({ timeout: 10_000 });
    await expect(page.getByRole("button", { name: "أرسل للمراجعة" })).toBeEnabled();
  });

  test("opening cards: a new row's first field takes focus, and from 1024 a card lays its fields out in columns (minor 4)", async ({ browser }) => {
    const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
    const page = await ctx.newPage();
    await page.goto("/design/inventory/stock/opening");
    await clickHydrated(page.getByRole("button", { name: "أضف سطراً" }));
    await expect(selectField(page, "رمز المخزن — السطر 2")).toBeFocused();
    const heights = await page.locator(".mz-table--edit tbody tr").evaluateAll((rows) => rows.map((r) => r.getBoundingClientRect().height));
    expect(Math.max(...heights)).toBeLessThan(300); // one column of label-over-field was 465px; in columns about 283
    await ctx.close();
  });

  test("phones at 360px: the write-off batch option and every box stay readable", async ({ browser }) => {
    const ctx = await browser.newContext({ viewport: { width: 360, height: 800 } });
    const page = await ctx.newPage();
    await page.goto("/design/inventory/stock/write-off-new");
    await expect(page.locator(".mz-table--edit").first()).toBeVisible();
    await page.evaluate(() => document.fonts.ready);
    expect(await cutBoxes(page)).toEqual([]);
    await ctx.close();
  });

  test("count: a refused entry blocks sending for review and is not counted as counted (I-2)", async ({ page }) => {
    await page.goto("/design/inventory/stock/count-sheet?error=1");
    await expect(page.getByTestId("count-progress")).toHaveText("عُدّت 3 أسطر من 6");
    await page.getByRole("button", { name: "أرسل للمراجعة" }).click();
    await expect(page.getByRole("dialog")).toHaveCount(0);
    await expect(page.getByText("صحّح الأرقام المرفوضة ثم احفظ العدّ قبل الإرسال: شاي سائب")).toBeVisible();
  });

  test("count review shows the difference that will be posted, what moved after each line was counted and what is left (I-5, T014)", async ({ page }) => {
    await page.goto("/design/inventory/stock/count-review");
    await expect(page.getByRole("columnheader", { name: "الفرق عند الاعتماد" })).toBeVisible();
    await expect(page.getByRole("columnheader", { name: "الرصيد بعد الاعتماد" })).toBeVisible();
    // 236 counted of 240, then two were sold: the difference is -4, not -2, and 234 are left
    await expect(page.getByRole("columnheader", { name: "تحرّك بعد العدّ" })).toBeVisible();
    const sugar = page.getByRole("row", { name: /سكر/ });
    for (const v of ["-2", "-4", "234"]) await expect(sugar.getByText(new RegExp(`^${v} `))).toBeVisible();
    await expect(page.getByText(/يبقى أثره على الرصيد/)).toBeVisible();
  });

  test("a cancellation after the counting is said apart from what moved, with what to do if the goods came back (T014)", async ({ page }) => {
    await page.goto("/design/inventory/stock/count-review?corrected=1");
    const note = page.getByText(/أُلغيت حركة واحدة بعد عدّ أصنافها/);
    await expect(note).toBeVisible();
    await expect(note).toContainText("أرز");
    await expect(note).toContainText("+2");
    await expect(note).toContainText("فأعد عدّ الصنف في جرد جديد");
    await page.goto("/design/inventory/stock/count-review");
    await expect(page.getByRole("columnheader", { name: "تحرّك بعد العدّ" })).toBeVisible();
    await expect(page.getByText(/بعد عدّ أصنافها/)).toHaveCount(0);
  });

  test("before a count is posted: the till that did not upload and the sales waiting are said on the page and in the dialog, and posting stays possible (T014)", async ({ page }) => {
    await page.goto("/design/inventory/stock/count-review?tills=1");
    await expect(page.getByText(/كاشير المدخل \(MAIN1\) عليه وردية مفتوحة ولم يرفع مبيعات منذ/)).toBeVisible();
    await clickHydrated(page.getByRole("button", { name: "اعتمد الجرد" }));
    const dialog = page.getByRole("dialog");
    await expect(dialog.getByText(/كاشير المدخل \(MAIN1\) عليه وردية مفتوحة/)).toBeVisible();
    await expect(dialog.getByText(/MAIN2.000118/)).toBeVisible();
    await expect(dialog.getByRole("button", { name: "اعتمد الجرد" })).toBeEnabled();
  });

  test("count: a line saves itself when it is left and says so (T014)", async ({ page }) => {
    await page.goto("/design/inventory/stock/count-sheet?slowSave=1");
    await expect(page.getByText(/كل صنف يُحفظ وحده/)).toBeVisible();
    const flour = page.getByLabel(/^المعدود — دقيق 25 كيلو/);
    await hydrated(flour);
    await flour.fill("4");
    await flour.press("Enter");
    await expect(page.getByText("يُحفظ…")).toBeVisible();
    await expect(page.getByText("حُفظ", { exact: true })).toBeVisible({ timeout: 10_000 });
    await expect(page.getByTestId("count-progress")).toHaveText("عُدّت 4 أسطر من 6");
  });

  test("a posted count that late sales reached: said on the list and on the count, and «correct the count» opens it with its items (T014)", async ({ page }) => {
    for (const screen of ["counts", "count-posted"]) {
      await page.goto(`/design/inventory/stock/${screen}?late=1`);
      const alert = page.getByRole("status").or(page.getByRole("alert")).filter({ hasText: "يحتاج تصحيحاً" });
      await expect(alert).toContainText("وصلت بعد اعتماده عمليتا بيع");
      await expect(alert.getByRole("link", { name: "صحّح الجرد" })).toHaveAttribute("href", /\/inventory\/counts\/new\?warehouse=[0-9a-f-]{36}&items=[0-9a-f-]{36}(,|%2C)[0-9a-f-]{36}/);
    }
    await page.goto("/design/inventory/stock/count-new?correct=1");
    await expect(page.getByRole("radio", { name: "أصناف أختارها" })).toBeChecked();
    await expect(page.getByRole("button", { name: /^احذف / })).toHaveCount(2);
    await expect(page.getByRole("button", { name: "ابدأ الجرد" })).toBeEnabled();
  });

  test("two fast scans before the first item's batches arrive keep both lines and the batches (I-6)", async ({ page }) => {
    const item = (id: string, code: string, name: string) => ({ id, code, nameAr: name, nameEn: null, kind: "stock", priceCurrency: "SDG", isWeighed: false, scaleCode: null,
      match: "code", matchedItemUnitId: null, units: [{ itemUnitId: `${id}-u`, unitId: "aaaaaaaa-0000-4000-8000-000000000001", nameAr: "حبة", factor: "1", barcodes: [], price: null }] });
    const A = "eeeeeeee-0000-4000-8000-000000000001";
    const B = "eeeeeeee-0000-4000-8000-000000000002";
    await page.route("**/api/inventory/lookup**", (r) => {
      const q = new URL(r.request().url()).searchParams.get("q");
      const it = q === "AAA" ? item(A, "AAA", "حليب مجفف") : item(B, "BBB", "عدس أحمر");
      return r.fulfill({ json: { ok: true, data: { items: [it], warnings: [] }, warnings: [] } });
    });
    await page.route("**/api/inventory/item-stock**", async (r) => {
      const id = new URL(r.request().url()).searchParams.get("item");
      if (id === A) await new Promise((x) => setTimeout(x, 1500));
      return r.fulfill({ json: { ok: true, data: { itemId: id, trackBatches: id === A, baseUnitId: "u", batches: id === A ? [{ id: "bbbbbbbb-0000-4000-8000-000000000099", batchNo: "LB-9", expiryDate: null, qty: "4" }] : [] }, warnings: [] } });
    });
    await page.goto("/design/inventory/stock/write-off-new");
    const picker = page.getByRole("combobox", { name: PICKER });
    await expect(page.getByLabel(/^الكمية — /)).toHaveCount(2);
    await picker.fill("AAA");
    await picker.press("Enter");
    await picker.fill("BBB");
    await picker.press("Enter");
    await expect(page.getByLabel(/^الكمية — /)).toHaveCount(4);
    await expect(selectField(page, "التشغيلة — حليب مجفف")).toBeVisible({ timeout: 5000 });
    await expect(page.getByLabel(/^الكمية — عدس أحمر/)).toBeVisible();
  });

  // I-6 residual: a lookup that answers must not wipe a second code typed meanwhile; scans are added in the order they were made
  const scanItem = (id: string, code: string, name: string) => ({ id, code, nameAr: name, nameEn: null, kind: "stock", priceCurrency: "SDG", isWeighed: false, scaleCode: null,
    match: "code", matchedItemUnitId: null, units: [{ itemUnitId: `${id}-u`, unitId: "aaaaaaaa-0000-4000-8000-000000000001", nameAr: "حبة", factor: "1", barcodes: [], price: null }] });
  const SCAN_A = "eeeeeeee-0000-4000-8000-000000000011";
  const SCAN_B = "eeeeeeee-0000-4000-8000-000000000012";
  /** AAA's lookup answers when `releaseA` is called; BBB's at once. No batches. */
  async function slowFirstLookup(page: Page) {
    let releaseA = () => {};
    const gate = new Promise<void>((done) => { releaseA = done; });
    await page.route("**/api/inventory/lookup**", async (r) => {
      const q = new URL(r.request().url()).searchParams.get("q");
      if (q === "AAA") await gate;
      const it = q === "AAA" ? scanItem(SCAN_A, "AAA", "حليب مجفف") : scanItem(SCAN_B, "BBB", "عدس أحمر");
      return r.fulfill({ json: { ok: true, data: { items: [it], warnings: [] }, warnings: [] } });
    });
    await page.route("**/api/inventory/item-stock**", (r) => r.fulfill({ json: { ok: true, data: { itemId: new URL(r.request().url()).searchParams.get("item"), trackBatches: false, baseUnitId: "u", batches: [] }, warnings: [] } }));
    return () => releaseA();
  }

  for (const when of ["before", "after"] as const) {
    test(`a second scan typed before the first lookup answers, its Enter ${when} that answer: both lines, in scan order (I-6)`, async ({ page }) => {
      const releaseA = await slowFirstLookup(page);
      await page.goto("/design/inventory/stock/write-off-new");
      const picker = page.getByRole("combobox", { name: PICKER });
      const qty = page.getByLabel(/^الكمية — /);
      await expect(qty).toHaveCount(2);
      await picker.fill("AAA");
      await picker.press("Enter");
      await picker.fill("BBB"); // typed while AAA is still being looked up
      if (when === "before") { await picker.press("Enter"); releaseA(); }
      else { releaseA(); await expect(qty).toHaveCount(3); await expect(picker).toHaveValue("BBB"); await picker.press("Enter"); }
      await expect(qty).toHaveCount(4);
      await expect(qty.nth(2)).toHaveAccessibleName(/^الكمية — حليب مجفف/);
      await expect(qty.nth(3)).toHaveAccessibleName(/^الكمية — عدس أحمر/);
      await expect(picker).toHaveValue("");
    });
  }

  test("count sheet: a second off-sheet scan typed before the first lookup answers is kept, both lines in scan order (I-6)", async ({ page }) => {
    const releaseA = await slowFirstLookup(page);
    await page.goto("/design/inventory/stock/count-sheet");
    const picker = page.getByRole("combobox", { name: PICKER });
    await expect(page.getByTestId("count-progress")).toBeVisible();
    await picker.fill("AAA");
    await picker.press("Enter");
    await picker.fill("BBB");
    releaseA();
    await expect(page.getByLabel(/^المعدود — حليب مجفف/)).toHaveCount(1);
    await expect(picker).toHaveValue("BBB");
    await picker.press("Enter");
    await expect(page.getByLabel(/^المعدود — عدس أحمر/)).toHaveCount(1);
    await expect(picker).toHaveValue("");
  });

  // M5-1: an unknown barcode/code stays in the box with the "no item" feedback; it is never cleared silently
  for (const screen of ["write-off-new", "count-sheet", "count-new"] as const) {
    test(`${screen}: an unknown code confirmed with Enter stays in the box with the no-item message, nothing is added (M5-1)`, async ({ page }) => {
      let answered = 0;
      await page.route("**/api/inventory/lookup**", async (r) => {
        await r.fulfill({ json: { ok: true, data: { items: [], warnings: [] }, warnings: [] } });
        answered += 1;
      });
      await page.goto(`/design/inventory/stock/${screen}`);
      if (screen === "count-new") { const radio = page.getByRole("radio", { name: "أصناف أختارها" }); await hydrated(radio); await radio.check(); }
      const picker = page.getByRole("combobox", { name: PICKER });
      await expect(picker).toBeEnabled();
      const lines = page.getByLabel(/^(الكمية|المعدود) — /);
      const chips = page.getByRole("button", { name: /^احذف / });
      const before = { lines: await lines.count(), chips: await chips.count() };
      await picker.fill("6290000000999");
      await picker.press("Enter");
      // both lookups (the Enter's exact one and the debounced search) have answered: nothing more will touch the box
      await expect.poll(() => answered).toBeGreaterThanOrEqual(2);
      await expect(page.getByRole("status").filter({ hasText: "لا صنف بهذا الاسم أو الرمز" })).toHaveCount(1);
      await expect(picker).toHaveValue("6290000000999");
      await expect(lines).toHaveCount(before.lines);
      await expect(chips).toHaveCount(before.chips);
    });
  }

  test("opening stock from a file: the template downloads, a file is read into rows, a bad row is marked before anything is sent (R45)", async ({ page }) => {
    await page.goto("/design/inventory/stock/opening");
    const download = page.waitForEvent("download");
    await page.getByRole("button", { name: "نزّل القالب" }).click();
    expect((await download).suggestedFilename()).toMatch(/\.csv$/);
    const posts: string[] = [];
    page.on("request", (r) => { if (r.method() === "POST") posts.push(r.url()); });
    const csv = "\ufeffرمز المخزن,رمز الصنف,الوحدة,الكمية,تكلفة الوحدة\r\nMAIN,SUG1,كرتونة,10,26500\r\nMAIN,RICE5,حبة,\"1,5\",8200\r\n";
    await expect(page.getByLabel("ملف المخزون الافتتاحي")).toBeEnabled();
    await page.getByLabel("ملف المخزون الافتتاحي").setInputFiles({ name: "opening.csv", mimeType: "text/csv", buffer: Buffer.from(csv) });
    await expect(page.getByText("قرأنا سطرين من الملف")).toBeVisible();
    await page.getByRole("button", { name: "افحص السطور" }).click();
    await expect(page.getByText(/السطر 3 في الملف/).first()).toBeVisible();
    expect(posts).toEqual([]);
  });
});
