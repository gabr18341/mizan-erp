import { createClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";

import { SUPABASE_URL, dbSkipReason, probeSupabase, readBody } from "./support";
import { openOptions, pickOption, selectField } from "./search-select";

// T003 Task 9a: the inventory catalog screens. DB-backed flows skip themselves (reason named) when Supabase is unreachable or
// would send real emails; CI runs them against the local stack with E2E_REQUIRE_SUPABASE=1, where they must run.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};

let lastEmail = "";

/**
 * Gives an item a real cost the way the product does: opening stock (10 pieces at `unitCost`) through the owner's own session
 * (inventory.opening + inventory.cost.view), which makes the average and the last cost `unitCost`.
 */
async function giveCost(email: string, companyUrl: string, itemCode: string, unitCost: string) {
  const companyId = companyUrl.split("/").pop()!.split("?")[0];
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await db.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`cost fixture: sign-in failed: ${signed.error.message}`);
  const wh = await db.from("warehouses").select("code").eq("company_id", companyId).eq("kind", "normal").limit(1).single();
  if (wh.error) throw new Error(`cost fixture: no warehouse: ${wh.error.message}`);
  const res = await db.rpc("opening_stock_apply", {
    p_company_id: companyId,
    p_rows: [{ warehouse_code: wh.data.code, item_code: itemCode, unit: "حبة", qty: "10", unit_cost: unitCost }],
  });
  if (res.error) throw new Error(`cost fixture: opening_stock_apply failed: ${res.error.message}`);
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

async function ownerWithCompany(page: Page, tag: string): Promise<string> {
  lastEmail = testEmail(tag);
  await signUp(page, lastEmail);
  await page.getByLabel("اسم الشركة").fill("بقالة الأمل");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  return page.url();
}

/** The owner invites a member of `role`, who signs up and accepts; returns that member's page (own browser context). */
async function memberOf(owner: Page, browser: Browser, companyUrl: string, role: string): Promise<Page> {
  const email = testEmail(role);
  await owner.goto(`${companyUrl}/settings/members`);
  await owner.getByLabel("البريد الإلكتروني").fill(email);
  await owner.getByLabel("الدور").selectOption(role);
  await owner.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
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

/** Fills the new-item form: code, name, base unit «حبة»; optional extras are done by the caller. */
async function startItem(page: Page, companyUrl: string, code: string, name: string) {
  await page.goto(`${companyUrl}/inventory/items/new`);
  await page.getByLabel("الرمز", { exact: true }).fill(code);
  await page.getByLabel("الاسم بالعربية").fill(name);
  await page.getByLabel("الوحدة الأساسية").selectOption({ label: "حبة" });
}

// Cost words, keys and the known figure: none may appear anywhere for a member without inventory.cost.view.
const COST_LEAK = /avg_cost|last_cost|stock_value|cost_base|avgCost|lastCost|stockValue|متوسط التكلفة|آخر تكلفة|1180\.5|1,180\.5/;

// Windows-1252 maps 0x80-0x9F to these characters; everything else up to 0xFF is itself.
const CP1252 = "\u20ac\u0081\u201a\u0192\u201e\u2026\u2020\u2021\u02c6\u2030\u0160\u2039\u0152\u008d\u017d\u008f\u0090\u2018\u2019\u201c\u201d\u2022\u2013\u2014\u02dc\u2122\u0161\u203a\u0153\u009d\u017e\u0178";
function fromWindows1252(text: string): string {
  const bytes: number[] = [];
  for (const ch of text) {
    const code = ch.codePointAt(0)!;
    const i = CP1252.indexOf(ch);
    if (i >= 0) bytes.push(0x80 + i);
    else if (code <= 0xff) bytes.push(code);
    else return text; // a real character outside Windows-1252: the body was already decoded correctly
  }
  return Buffer.from(bytes).toString("utf8");
}

test.describe("inventory catalog screens (no database needed)", () => {
  test("bulk price update: the unknown-outcome guard survives closing and reopening the dialog, and is lifted only by the review confirmation (N-2)", async ({ page }) => {
    await page.goto("/design/inventory/price-lists?bulk=uncertain");
    let dlg = page.getByRole("dialog");
    await expect(dlg.getByRole("button", { name: "طبّق التحديث" })).toBeDisabled();
    await dlg.getByRole("button", { name: "ألغِ" }).first().click();
    await expect(dlg).toHaveCount(0);
    await page.getByRole("button", { name: "تحديث جماعي للأسعار" }).click();
    dlg = page.getByRole("dialog");
    await expect(dlg.getByRole("button", { name: "طبّق التحديث" })).toBeDisabled();
    await expect(dlg.getByText("لم نتأكد من نتيجة تحديث سابق")).toBeVisible();
    await dlg.getByRole("button", { name: "راجعت الأسعار وأريد المتابعة" }).click();
    await expect(dlg.getByRole("button", { name: "طبّق التحديث" })).toBeEnabled();
  });

  test("bulk price update: an answer lost in transit offers a safe retry that sends the SAME request id; the next confirmation gets a new one (R40 / DB I-5)", async ({ page }) => {
    const ids: (string | undefined)[] = [];
    await page.route("**/*", (route) => {
      const req = route.request();
      const body = req.postData() ?? "";
      if (req.method() === "POST" && req.headers()["next-action"] && body.includes("percent")) {
        ids.push(body.match(/"requestId":"([0-9a-f-]{36})"/)?.[1]);
        if (ids.length === 1) return route.abort("failed");   // the first apply never answers: outcome unknown
      }
      return route.fallback();
    });
    await page.goto("/design/inventory/price-lists?bulk=1");
    const dlg = page.getByRole("dialog");
    await dlg.getByRole("button", { name: "طبّق التحديث" }).click();
    await expect(dlg.getByText("لا نعرف إن كان التحديث قد طُبّق")).toBeVisible();
    await expect(dlg.getByText("إعادة المحاولة من هنا آمنة")).toBeVisible();
    const retry = dlg.getByRole("button", { name: "أعد المحاولة بالطلب نفسه" });
    await expect(retry).toBeEnabled();
    await retry.click();
    await expect.poll(() => ids.length).toBe(2);
    expect(ids[0]).toMatch(/^[0-9a-f-]{36}$/);
    expect(ids[1]).toBe(ids[0]);
    // the preview has no session, so the retry is refused before the server looks for the first apply: still unknown, the same id again
    await expect(dlg.getByText("لم يُطبَّق التحديث")).toBeVisible();
    await expect(retry).toBeEnabled();
    await retry.click();
    await expect.poll(() => ids.length).toBe(3);
    expect(ids[2]).toBe(ids[0]);
    // the dialog's id is gone once the page is left: the per-list lock (second line) asks for the review, and the next apply is a new request
    await page.goto("/design/inventory/price-lists?bulk=1");
    const again = page.getByRole("dialog");
    await expect(again.getByText("لم نتأكد من نتيجة تحديث سابق")).toBeVisible();
    await expect(again.getByRole("button", { name: "طبّق التحديث" })).toBeDisabled();
    await again.getByRole("button", { name: "راجعت الأسعار وأريد المتابعة" }).click();
    await again.getByRole("button", { name: "طبّق التحديث" }).click();
    await expect.poll(() => ids.length).toBe(4);
    expect(ids[3]).toMatch(/^[0-9a-f-]{36}$/);
    expect(ids[3]).not.toBe(ids[0]);
  });

  test("labels: the branch of the prices is chosen on the screen and named in the summary (N-1)", async ({ page }) => {
    await page.goto("/design/inventory/labels?layout=roll-50x30");
    const branch = selectField(page.getByRole("main"), "الفرع");
    await expect(branch).toBeVisible();
    await expect((await openOptions(branch)).getByRole("option")).toHaveCount(2);
    await page.keyboard.press("Escape");
    await expect(page.getByTestId("label-priced-from")).toContainText("الفرع الرئيسي");
    await pickOption(branch, "فرع الخرطوم");
    await expect(page.getByTestId("label-priced-from")).toContainText("فرع الخرطوم");
  });

  test("labels: the printer offset is kept per browser and moves the labels (m-3)", async ({ page }) => {
    await page.goto("/design/inventory/labels?layout=a4-3x8");
    const first = page.getByTestId("label").first();
    const before = await first.evaluate((el) => (el as HTMLElement).style.top);
    await page.getByLabel("إزاحة الطباعة من الأعلى (مم)").fill("2");
    await expect.poll(() => first.evaluate((el) => (el as HTMLElement).style.top)).not.toBe(before);
    await page.reload();
    await expect(page.getByLabel("إزاحة الطباعة من الأعلى (مم)")).toHaveValue("2");
  });

  test("labels: the A4 sheet and the roll layout print the chosen labels", async ({ page }) => {
    await page.goto("/design/inventory/labels?layout=a4-3x8");
    const sheet = page.getByTestId("label-sheet");
    await expect(sheet).toHaveAttribute("data-layout", "a4-3x8");
    await expect(sheet.getByTestId("label")).toHaveCount(5);
    await expect(sheet.getByTestId("label").first()).toContainText("سكر الأمل 1 كيلو");
    await expect(page.getByRole("button", { name: "اطبع الملصقات" })).toBeEnabled();
    await page.goto("/design/inventory/labels?layout=roll-50x30");
    await expect(page.getByTestId("label-sheet")).toHaveAttribute("data-layout", "roll-50x30");
    await expect(page.getByTestId("label-sheet").getByTestId("label")).toHaveCount(5);
  });

  test("items list: the cost column exists for a member who may see cost and is absent from the DOM for the cashier", async ({ page }) => {
    await page.goto("/design/inventory/items");
    await expect(page.getByRole("columnheader", { name: "متوسط التكلفة" })).toBeVisible();
    await page.goto("/design/inventory/items?as=cashier");
    await expect(page.getByRole("table")).toBeVisible();
    await expect(page.getByRole("columnheader", { name: "متوسط التكلفة" })).toHaveCount(0);
    await expect(page.getByRole("columnheader", { name: "آخر تكلفة" })).toHaveCount(0);
    expect(await page.content()).not.toMatch(/متوسط التكلفة|آخر تكلفة/);
    await expect(page.getByRole("link", { name: "صنف جديد" })).toHaveCount(0);
  });

  test("lookup by barcode: the typed barcode finds the item and names the matched carton", async ({ page }) => {
    await page.goto("/design/inventory/items?lookup=6221111111112");
    const hit = page.getByTestId("lookup-results");
    await expect(hit).toContainText("سكر الأمل 1 كيلو");
    await expect(hit).toContainText("كرتونة");
    await expect(hit).toContainText("باركود");
  });

  test("import preview: the bad row is marked with its message and apply stays disabled", async ({ page }) => {
    await page.goto("/design/inventory/import?state=bad");
    const bad = page.getByTestId("import-row-3");
    await expect(bad).toHaveAttribute("data-bad", "true");
    await expect(bad).toContainText("فاصلة عشرية");
    await expect(page.getByRole("button", { name: "طبّق الاستيراد" })).toBeDisabled();
    await page.goto("/design/inventory/import?state=ok");
    await expect(page.getByRole("button", { name: "طبّق الاستيراد" })).toBeEnabled();
  });

  test("mobile (390px): inventory previews do not overflow the page", async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    for (const path of ["/design/inventory/items", "/design/inventory/item-form", "/design/inventory/categories", "/design/inventory/units",
      "/design/inventory/price-lists", "/design/inventory/import?state=bad", "/design/inventory/labels?layout=a4-3x8"]) {
      await page.goto(path);
      const w = await page.evaluate(() => ({ scroll: document.documentElement.scrollWidth, inner: window.innerWidth }));
      expect(w.scroll, path).toBeLessThanOrEqual(w.inner);
    }
  });
});

test.describe("inventory catalog flows (need the database)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("create an item with a carton of 24 and two barcodes, then find it by the carton's barcode", async ({ page }) => {
    const company = await ownerWithCompany(page, "item");
    await startItem(page, company, "SUG1", "سكر الأمل 1 كيلو");
    await page.getByRole("button", { name: "أضف وحدة" }).click();
    await page.getByLabel("الوحدة 2").selectOption({ label: "كرتونة" });
    await page.getByLabel("المعامل 2").fill("24");
    await page.getByLabel("باركود جديد للوحدة 1").fill("6221111111111");
    await page.getByRole("button", { name: "أضف باركود للوحدة 1" }).click();
    await page.getByLabel("باركود جديد للوحدة 2").fill("6221111111112");
    await page.getByRole("button", { name: "أضف باركود للوحدة 2" }).click();
    await page.getByLabel("سعر قطاعي — حبة").fill("1500");
    await page.getByLabel("سعر قطاعي — كرتونة").fill("34000");
    await page.getByRole("button", { name: "احفظ الصنف" }).click();
    await expect(page.getByText("حُفظ الصنف")).toBeVisible({ timeout: 20_000 });
    await expect(page).toHaveURL(/\/inventory\/items\/[0-9a-f-]{36}(\?saved=1)?$/);

    await page.goto(`${company}/inventory/items`);
    await page.getByLabel("ابحث بالاسم أو الرمز أو الباركود").fill("6221111111112");
    const hit = page.getByTestId("lookup-results");
    await expect(hit).toContainText("سكر الأمل 1 كيلو", { timeout: 15_000 });
    await expect(hit).toContainText("كرتونة");
    // the same barcode on another item is refused with the barcode named
    await startItem(page, company, "SUG2", "سكر آخر");
    await page.getByLabel("باركود جديد للوحدة 1").fill("6221111111112");
    await page.getByRole("button", { name: "أضف باركود للوحدة 1" }).click();
    await page.getByRole("button", { name: "احفظ الصنف" }).click();
    await expect(page.getByRole("alert").filter({ hasText: "6221111111112" })).toBeVisible();
  });

  test("a dollar-priced item shows a new pound price after the exchange rate changes", async ({ page }) => {
    const company = await ownerWithCompany(page, "usd");
    await page.getByRole("button", { name: /حدّث سعر الدولار/ }).click();
    const dialog = page.getByRole("dialog", { name: "سعر الدولار اليوم" });
    await dialog.getByLabel("سعر الدولار بالجنيه").fill("2650");
    await dialog.getByRole("button", { name: "احفظ السعر" }).click();
    await expect(page.getByTestId("usd-rate")).toHaveText("2,650");

    await startItem(page, company, "USD1", "جهاز بالدولار");
    await page.getByLabel("عملة التسعير").selectOption("USD");
    await page.getByLabel("سعر قطاعي — حبة").fill("10");
    await page.getByRole("button", { name: "احفظ الصنف" }).click();
    await expect(page.getByText("حُفظ الصنف")).toBeVisible({ timeout: 20_000 });
    const sdg = page.getByTestId("sdg-price-حبة");
    await expect(sdg).toContainText("26,500");

    await page.getByRole("button", { name: /حدّث سعر الدولار/ }).click();
    await dialog.getByLabel("سعر الدولار بالجنيه").fill("2700");
    await dialog.getByRole("button", { name: "احفظ السعر" }).click();
    await expect(page.getByTestId("usd-rate")).toHaveText("2,700");
    await page.reload();
    await expect(page.getByTestId("sdg-price-حبة")).toContainText("27,000");
  });

  test("import: a bad row is highlighted, nothing is applied until the file is corrected", async ({ page }) => {
    const company = await ownerWithCompany(page, "imp");
    await page.goto(`${company}/inventory/items/import`);
    const head = "الرمز,الاسم,الوحدة الأساسية,الوحدات,سعر القطاعي\n";
    const bad = head + 'IMP1,أرز,حبة,كرتونة:12,100\nIMP2,عدس,حبة,,"3,25"\n';
    await expect(page.getByLabel("ملف الأصناف")).toBeEnabled();
    await page.getByLabel("ملف الأصناف").setInputFiles({ name: "items.csv", mimeType: "text/csv", buffer: Buffer.from("﻿" + bad) });
    const row = page.getByTestId("import-row-2");
    await expect(row).toHaveAttribute("data-bad", "true", { timeout: 15_000 });
    await expect(row).toContainText("فاصلة عشرية");
    await expect(page.getByRole("button", { name: "طبّق الاستيراد" })).toBeDisabled();
    // nothing was created
    await page.goto(`${company}/inventory/items`);
    await expect(page.getByText("IMP1")).toHaveCount(0);

    await page.goto(`${company}/inventory/items/import`);
    const good = head + 'IMP1,أرز,حبة,كرتونة:12,100\nIMP2,عدس,حبة,,٣٫٢٥\n';
    await expect(page.getByLabel("ملف الأصناف")).toBeEnabled();
    await page.getByLabel("ملف الأصناف").setInputFiles({ name: "items.csv", mimeType: "text/csv", buffer: Buffer.from("﻿" + good) });
    await expect(page.getByRole("button", { name: "طبّق الاستيراد" })).toBeEnabled({ timeout: 15_000 });
    await page.getByRole("button", { name: "طبّق الاستيراد" }).click();
    await expect(page.getByTestId("import-done")).toContainText("صنفان", { timeout: 20_000 });
    await page.goto(`${company}/inventory/items`);
    await expect(page.getByText("IMP1")).toBeVisible();
  });

  test("bulk price update asks first, stating the scope and the count, then applies", async ({ page }) => {
    const company = await ownerWithCompany(page, "bulk");
    await startItem(page, company, "B1", "صنف أول");
    await page.getByLabel("سعر قطاعي — حبة").fill("1000");
    await page.getByRole("button", { name: "احفظ الصنف" }).click();
    await expect(page.getByText("حُفظ الصنف")).toBeVisible({ timeout: 20_000 });
    await page.goto(`${company}/inventory/price-lists`);
    await page.getByRole("button", { name: "تحديث جماعي للأسعار" }).click();
    const dialog = page.getByRole("dialog", { name: "تحديث جماعي للأسعار" });
    await dialog.getByLabel("النسبة %").fill("10");
    await dialog.getByRole("button", { name: "راجع التحديث" }).click();
    await expect(dialog.getByTestId("bulk-confirm")).toContainText("سعر واحد");
    await expect(dialog.getByTestId("bulk-confirm")).toContainText("قطاعي");
    await dialog.getByRole("button", { name: "طبّق التحديث" }).click();
    await expect(page.getByText("حُدّث سعر واحد")).toBeVisible({ timeout: 20_000 });
  });

  test("the cashier sees the catalog but no cost: not in the pages, not in any response of the whole flow", async ({ page, browser }) => {
    const company = await ownerWithCompany(page, "cost");
    const ownerEmail = lastEmail;
    await startItem(page, company, "C1", "صنف للتكلفة");
    await page.getByRole("button", { name: "احفظ الصنف" }).click();
    await expect(page.getByText("حُفظ الصنف")).toBeVisible({ timeout: 20_000 });
    // real cost data: 10 pieces received at 1180.5 each (opening stock through the owner's own session): average and last cost = 1180.5
    await giveCost(ownerEmail, company, "C1", "1180.5");

    await page.goto(`${company}/inventory/items`);
    await expect(page.getByRole("columnheader", { name: "متوسط التكلفة" })).toBeVisible();
    await expect(page.getByRole("row", { name: /C1/ })).toContainText("1,180.5");

    const cashier = await memberOf(page, browser, company, "cashier");
    // every response body is awaited before anything is asserted (a late prefetch cannot slip past), and a body that cannot be read fails the test
    const pending: Promise<{ url: string; type: string; body: string; rsc: boolean; unreadable: boolean }>[] = [];
    cashier.on("response", (r) => {
      if (r.status() >= 300 && r.status() < 400) return; // redirects carry no body
      const type = r.headers()["content-type"] ?? "";
      if (!/html|json|x-component|text\/plain/.test(type)) return;
      // a flight (RSC) response is recognised by its content type AND by the request that asked for it (the RSC header or the _rsc parameter)
      const rsc = /text\/x-component/.test(type) && (r.request().headers()["rsc"] === "1" || /[?&]_rsc=/.test(r.url()));
      // a flight response carries no charset, so the body arrives decoded as Windows-1252 (Arabic as mojibake: the old "blind" capture);
      // when the text is made only of such characters, the bytes are re-read as UTF-8
      // a body the browser dropped (a prefetch cancelled by the click's navigation) is fetched again through the cashier's own session and
      // scanned: prefetch responses are not skipped, they are a place cost data could leak
      pending.push(readBody(r, cashier.context(), { strict: true }).then((b) => ({ url: b.url, type, body: fromWindows1252(b.text), rsc, unreadable: b.unreadable })));
    });
    await cashier.goto(`${company}/inventory/items`);
    await expect(cashier.getByText("صنف للتكلفة")).toBeVisible();
    await expect(cashier.getByRole("columnheader", { name: "متوسط التكلفة" })).toHaveCount(0);
    await cashier.getByLabel("ابحث بالاسم أو الرمز أو الباركود").fill("C1");
    await expect(cashier.getByTestId("lookup-results")).toContainText("صنف للتكلفة", { timeout: 15_000 });
    // a client-side navigation: its flight payload is a response too
    const itemLink = cashier.getByTestId("lookup-results").getByRole("link", { name: /صنف للتكلفة/ });
    const itemPath = new URL((await itemLink.getAttribute("href")) ?? "", cashier.url()).pathname;
    await itemLink.click(); // the one real client navigation of the flow
    await expect(cashier.getByRole("heading", { name: "صنف للتكلفة" })).toBeVisible();
    await expect(cashier.getByRole("button", { name: "احفظ الصنف" })).toHaveCount(0);
    await cashier.goto(`${company}/inventory`);
    await cashier.goto(`${company}/inventory/items/new`);

    await cashier.waitForLoadState("networkidle");
    const dom = await cashier.content();
    const bodies = await Promise.all(pending);
    // a body that cannot be read, not even again, fails the test
    expect(bodies.filter((b) => b.unreadable).map((b) => b.url)).toEqual([]);
    for (const text of [dom, ...bodies.map((b) => b.body)]) {
      expect(text).not.toMatch(COST_LEAK);
    }
    expect(bodies.some((b) => b.url.includes("/api/inventory/lookup"))).toBe(true);
    // m-14 / m2-11: the flight (RSC) payload of the client navigation really was captured. An RSC response for the item's own route
    // (matched on the request URL and on the RSC request header or _rsc parameter, not on the page URL) must exist, and a captured
    // flight body must carry the item's name: if none does, the capture is blind there and this test must say so, not pass.
    const flight = bodies.filter((b) => b.rsc);
    const seen = flight.map((b) => `${new URL(b.url).pathname} ${b.body.length}B`).join("\n");
    expect(flight.length, `no RSC response captured; saw:\n${bodies.map((b) => b.type + " " + b.url).join("\n")}`).toBeGreaterThan(0);
    const forItem = flight.filter((b) => new URL(b.url).pathname === itemPath);
    expect(forItem.length, `no RSC response for ${itemPath}; RSC responses:\n${seen}`).toBeGreaterThan(0);
    // the name as flight carries it: raw, or JSON \u-escaped
    const nameVariants = ["صنف للتكلفة", JSON.stringify("صنف للتكلفة").slice(1, -1), [..."صنف للتكلفة"].map((c) => (c === " " ? " " : "\\u" + c.charCodeAt(0).toString(16).padStart(4, "0"))).join("")];
    const sample = forItem.map((b) => { const i = b.body.indexOf("C1"); return `[${b.body.length}B] ${i < 0 ? b.body.slice(0, 300) : b.body.slice(Math.max(0, i - 150), i + 250)}`; }).join("\n---\n");
    expect(forItem.some((b) => nameVariants.some((v) => b.body.includes(v))), `the item's flight payloads do not contain its name (blind capture?):\n${seen}\nsamples:\n${sample}`).toBe(true);
    expect(flight.every((b) => !COST_LEAK.test(b.body))).toBe(true);
    // the document loads too, and the pages carry the item the cashier may see
    expect(bodies.filter((b) => /html/.test(b.type)).length).toBeGreaterThan(0);
  });
});
