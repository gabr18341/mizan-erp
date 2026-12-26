import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { devices, expect, test } from "@playwright/test";
import type { Browser, BrowserContext, BrowserContextOptions, Page, Request, Response } from "@playwright/test";
import { SUPABASE_URL, codeIn, dbSkipReason, newestMail, probeSupabase, readBody, joinByInvite } from "./support";

// The point of sale against a real database (CI: local stack, E2E_REQUIRE_SUPABASE=1; elsewhere it names why it skips), T004 Task 8:
// a cashier sells offline after a reload, the queue is uploaded once the network is back (no duplicates), a scanned item shows in
// under 100 ms, no cost reaches the device, a discount above the branch limit asks for a manager's PIN, and the receipt prints at 80 mm.
// Fix wave 3: the till checks the members' OFFLINE POS PIN (pos_pin_set, a secret apart from the approval PIN); each member sets it in
// their own settings (round 1: never on the shared till), the owner can clear a forgotten one; the upload is one ordered docs list; a
// drawer movement names its counter account.
const PASSWORD = "E2e-pass-" + Date.now();
const OWNER_PIN = "4826";
const CASHIER_PIN = "1357";
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};
// cost data (keys and the fixture's figure) must not reach the device in any response; the screen must not show the word either
// (responses do carry the word: the page embeds the whole message catalog, labels of other screens, not data)
const COST_DATA = /cost_amount|avg_cost|last_cost|unit_cost|stock_value|avgCost|lastCost|unitCost|7350\.25|7,350\.25/;
const COST_ON_SCREEN = /التكلفة|7350\.25|7,350\.25/;
const SCAN = "امسح الباركود أو ابحث عن صنف (F1)";

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

type World = { companyId: string; terminalId: string; owner: SupabaseClient; barcode: string; itemName: string; ownerEmail: string;
  /** an item with NO barcode, sold at 2,500 (review I3: the card is the only way to sell it) */
  loose: { code: string; name: string } };

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};

async function signIn(email: string) {
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await db.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  return db;
}

/**
 * An owner with a company, an item sold at 5,000 with a barcode and 100 in stock, an item with no barcode sold at 2,500 with 50 in stock,
 * an approved terminal, and the owner's POS PIN.
 */
async function world(page: Page): Promise<World> {
  const email = testEmail("pos-owner");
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
  // the owner approves on the till with the OFFLINE POS PIN (the approval PIN never reaches a device)
  must(await owner.rpc("pos_pin_set", { p_company_id: companyId, p_pin: OWNER_PIN }), "pos_pin_set");
  const wh = must(await owner.from("warehouses").select("id,code,branch_id").eq("company_id", companyId).eq("kind", "normal").single(), "warehouse") as { id: string; code: string; branch_id: string };
  const unit = must(await owner.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await owner.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).single(), "price list") as { id: string };
  const code = `RIC${stamp().slice(-6)}`;
  const barcode = `629${stamp().slice(-10)}`;
  const itemName = "أرز النيل 1 كيلو";
  must(await owner.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code, name_ar: itemName, kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1, barcodes: [barcode] }],
    prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }],
  } }), "item_upsert");
  const loose = { code: `BRD${stamp().slice(-6)}`, name: "خبز بلدي طازج" };
  must(await owner.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code: loose.code, name_ar: loose.name, kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1, barcodes: [] }],
    prices: [{ price_list_id: list.id, unit_id: unit.id, price: 2500 }],
  } }), "item_upsert (no barcode)");
  must(await owner.rpc("opening_stock_apply", { p_company_id: companyId, p_rows: [
    { warehouse_code: wh.code, item_code: code, unit: "حبة", qty: "100", unit_cost: "7350.25" },
    { warehouse_code: wh.code, item_code: loose.code, unit: "حبة", qty: "50", unit_cost: "1200" },
  ] }), "opening");
  const reg = must(await owner.rpc("terminal_register", { p_company_id: companyId, p_branch_id: wh.branch_id, p_name: "الكاشير 1", p_fingerprint: `fp-${stamp()}` }), "terminal_register") as { id: string };
  must(await owner.rpc("terminal_approve", { p_company_id: companyId, p_terminal_id: reg.id }), "terminal_approve");
  return { companyId, terminalId: reg.id, owner, barcode, itemName, ownerEmail: email, loose };
}

/** The owner invites a cashier of the main branch; the cashier signs up in a context of its own and sets their POS PIN in their settings. */
async function cashier(ownerPage: Page, browser: Browser, w: World, options: BrowserContextOptions = {}): Promise<{ context: BrowserContext; page: Page; email: string }> {
  const email = testEmail("pos-cashier");
  await ownerPage.goto(`/${w.companyId}/settings/members`);
  await ownerPage.getByLabel("البريد الإلكتروني").fill(email);
  await ownerPage.getByLabel("الدور").selectOption("cashier");
  await ownerPage.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await ownerPage.getByRole("button", { name: "أرسل الدعوة" }).click();
  const link = await ownerPage.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
  const context = await browser.newContext(options);
  // print-frame.ts keeps the printed document in a CLOSED shadow root (tools that walk open roots must not find a second <body>);
  // the test keeps its own handle on that root to read what was printed
  await context.addInitScript(() => {
    const attach = Element.prototype.attachShadow;
    Element.prototype.attachShadow = function (this: Element, init: ShadowRootInit) {
      const root = attach.call(this, init);
      if (this.localName === "mizan-print") Object.defineProperty(this, "__printRoot", { value: root });
      return root;
    };
  });
  // every print() is recorded instead of opening the dialog: the document printed (print-frame.ts puts it in the shadow root of
  // <mizan-print> in the page; phones print the top page, not a frame), else the page itself
  await context.addInitScript(() => {
    window.print = () => {
      const top = window.top as Window & { __printed?: string[] };
      const root = (document.querySelector("mizan-print") as (Element & { __printRoot?: ShadowRoot }) | null)?.__printRoot;
      top.__printed = [...(top.__printed ?? []), root ? root.innerHTML : document.documentElement.outerHTML];
    };
  });
  const page = await context.newPage();
  await joinByInvite(page, link, PASSWORD);
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  // the cashier's own POS PIN, in the account's settings (a first PIN needs no current one)
  await page.goto(`/${w.companyId}/settings/pos-pin`);
  // exact names: «الرمز الجديد» is also part of «أعد كتابة الرمز الجديد» (the form's three fields: current, new, new again)
  await page.getByLabel("الرمز الجديد", { exact: true }).fill(CASHIER_PIN);
  await page.getByLabel("أعد كتابة الرمز الجديد", { exact: true }).fill(CASHIER_PIN);
  await page.getByRole("button", { name: "احفظ الرمز" }).click();
  await expect(page.getByText(/حُفظ رمز نقطة البيع/)).toBeVisible({ timeout: 15_000 });
  // changing it needs the current one: a wrong current PIN is not accepted
  await page.getByLabel("الرمز الحالي", { exact: true }).fill("9999");
  await page.getByLabel("الرمز الجديد", { exact: true }).fill("2468");
  await page.getByLabel("أعد كتابة الرمز الجديد", { exact: true }).fill("2468");
  await page.getByRole("button", { name: "احفظ الرمز" }).click();
  await expect(page.getByText("لم يُقبل التغيير. تأكد من الرمز الحالي.")).toBeVisible();
  return { context, page, email };
}

/** Opens the POS, waits for the service worker, signs the cashier in with the POS PIN and opens a shift. */
async function startSelling(page: Page, w: World) {
  const bodies: Promise<{ text: string; url: string; unreadable: boolean }>[] = [];
  page.on("response", (r) => {
    if (/\/_next\/static\/|\.(woff2?|png|ico|svg|css)(\?|$)|\/serwist\//.test(r.url())) return;
    bodies.push(readBody(r, page.context()));
  });
  await page.goto(`/pos/${w.terminalId}?company=${w.companyId}`);
  // O41 (nav N4b): the till opens only for the account signed in on the device; there is no choice of another cashier
  await expect(page.getByRole("heading", { name: "افتح شاشة البيع" })).toBeVisible({ timeout: 30_000 });
  await expect(page.getByText(/الحساب المسجّل على هذا الجهاز:/)).toBeVisible();
  await expect(page.getByLabel("الكاشير", { exact: true })).toHaveCount(0);
  await page.evaluate(async () => { await navigator.serviceWorker.ready; });
  await expect.poll(() => page.evaluate(() => !!navigator.serviceWorker.controller), { timeout: 15_000 }).toBe(true);
  // the lock screen only points to where a PIN is set; it sets none
  await expect(page.getByRole("button", { name: /اضبط رمز/ })).toHaveCount(0);
  await page.getByLabel("رمز نقطة البيع (PIN)", { exact: true }).fill(CASHIER_PIN);
  await page.getByRole("button", { name: "ابدأ البيع" }).click();
  await page.getByLabel("النقدية الافتتاحية في الدرج").fill("10000");
  await page.getByRole("button", { name: "افتح الوردية" }).click();
  await expect(page.getByLabel(SCAN)).toBeFocused();
  return async () => {
    const all = await Promise.all(bodies);
    // a body lost to a reload, an offline switch or a hard navigation is empty here (readBody, not strict); a readable replay is scanned
    return all.map((b) => b.text).join("\n");
  };
}

async function sellOne(page: Page, w: World) {
  // T005 Task 13b (the flaky O41 round 1, CI): the till ignores F12 while a dialog is up (the open-shift dialog just answered, a Z
  // report, an approval: PosTill `keys`, E4-M4) and acts on the cart only once the scanned line is in it. So wait for the real signals,
  // never a sleep: no dialog, then the scanned line in the cart, then F12.
  await expect(page.getByRole("dialog")).toHaveCount(0, { timeout: 30_000 });
  await page.getByLabel(SCAN).fill(w.barcode);
  await page.getByLabel(SCAN).press("Enter");
  await expect(page.getByLabel(`كمية ${w.itemName}`, { exact: true })).toBeVisible({ timeout: 15_000 });
  await page.keyboard.press("F12");
  await page.getByLabel("المبلغ المستلم").fill("5000");
  await page.getByRole("button", { name: "أكمل البيع" }).click();
  // the payment dialog closes once the sale is saved (and printed); the last sale takes the total's place (pos-cashier-ux H3)
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await expect(page.getByTestId("pos-last-sale")).toContainText("تم البيع");
}

test.describe("point of sale", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("sells offline after a reload, uploads the queue once online, no duplicates", async ({ page, browser }) => {
    test.setTimeout(300_000);
    const w = await world(page);
    const c = await cashier(page, browser, w);
    const responses = await startSelling(c.page, w);

    // a scanned item shows in under 100 ms
    const ms = await c.page.evaluate(async ({ code, name }) => {
      const input = [...document.querySelectorAll("input")].find((i) => i.labels?.[0]?.textContent?.includes("امسح"))!;
      const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!;
      const count = () => document.body.innerText.split(name).length;
      const before = count();
      const shown = new Promise<number>((resolve) => {
        const obs = new MutationObserver(() => {
          if (count() > before) { obs.disconnect(); resolve(performance.now()); }
        });
        obs.observe(document.body, { childList: true, subtree: true, characterData: true });
      });
      const t0 = performance.now();
      setter.call(input, code);
      input.dispatchEvent(new Event("input", { bubbles: true }));
      input.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
      return (await shown) - t0;
    }, { code: w.barcode, name: w.itemName });
    expect(ms).toBeLessThan(100);
    await c.page.keyboard.press("F12");
    await c.page.getByLabel("المبلغ المستلم").fill("10000");
    await c.page.getByRole("button", { name: "أكمل البيع" }).click();
    await expect(c.page.getByText("الباقي: 5,000.00")).toBeVisible();
    // pos-cashier-ux H3: the change to give back is the large figure until the next item
    await expect(c.page.getByTestId("pos-last-sale")).toContainText("رجّع للزبون");
    await expect(c.page.getByTestId("pos-last-sale")).toContainText("5,000.00");

    // the receipt went to the print dialog, 80 mm, with its number and QR code
    await expect.poll(() => c.page.evaluate(() => (window as Window & { __printed?: string[] }).__printed?.length ?? 0)).toBe(1);
    const receipt = await c.page.evaluate(() => (window as Window & { __printed?: string[] }).__printed![0]);
    expect(receipt).toContain("size: 80mm");
    expect(receipt).toMatch(/-000001/);
    expect(receipt).toContain("<svg");
    await expect(c.page.getByText("متصل", { exact: true })).toBeVisible({ timeout: 30_000 });

    // offline: the page comes back from the service worker and keeps selling
    await c.context.setOffline(true);
    // T014-2: the notification centre is on every page, the till too; its files are the worker's like the till's own
    const failed: string[] = [];
    const network: string[] = [];
    const onFailed = (r: Request) => { if (r.url().includes("/_next/static/")) failed.push(r.url()); };
    const onAnswer = (r: Response) => { if (r.url().includes("/_next/static/") && !r.fromServiceWorker()) network.push(r.url()); };
    c.page.on("requestfailed", onFailed);
    c.page.on("response", onAnswer);
    await c.page.reload();
    await expect(c.page.getByLabel(SCAN)).toBeVisible({ timeout: 30_000 });
    await expect(c.page.locator(".mz-notes [aria-live=assertive]")).toBeAttached();
    await expect(c.page.locator(".mz-notes [aria-live=polite]")).toBeAttached();
    expect(await c.page.evaluate(() => navigator.serviceWorker.controller?.scriptURL)).toContain("/serwist/sw.js");
    expect({ failed, network }).toEqual({ failed: [], network: [] });
    c.page.off("requestfailed", onFailed);
    c.page.off("response", onAnswer);
    for (let k = 0; k < 20; k++) await sellOne(c.page, w);
    await expect(c.page.getByText("بدون اتصال — 20 فاتورة في الانتظار")).toBeVisible();

    // back online: the queue is uploaded and empties
    await c.context.setOffline(false);
    await expect(c.page.getByText("متصل", { exact: true })).toBeVisible({ timeout: 90_000 });
    const rows = must(await w.owner.from("sales_invoices").select("id,number").eq("company_id", w.companyId).eq("terminal_id", w.terminalId), "invoices") as { id: string; number: string }[];
    expect(rows).toHaveLength(21);
    expect(new Set(rows.map((r) => r.number)).size).toBe(21);

    // no cost reached the cashier's device, on screen or in any response
    expect(await c.page.locator("body").innerText()).not.toMatch(COST_ON_SCREEN);
    expect(await responses()).not.toMatch(COST_DATA);
  });

  test("review I3: an item with no barcode is tapped on its card, its quantity typed, sold offline; the posted line is that item", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const c = await cashier(page, browser, w);
    await startSelling(c.page, w);
    await expect(c.page.getByText("متصل", { exact: true })).toBeVisible({ timeout: 30_000 });
    await c.context.setOffline(true);
    // the card is the only way to sell it: no barcode to scan
    await c.page.getByRole("group", { name: "الأصناف", exact: true }).getByRole("button", { name: new RegExp(w.loose.name) }).first().click();
    const qty = c.page.getByLabel(`كمية ${w.loose.name}`, { exact: true });
    await expect(qty).toHaveValue("1");
    await qty.fill("3");
    await qty.press("Enter");
    await expect(c.page.getByTestId("pos-total")).toContainText("7,500.00");
    await c.page.keyboard.press("F12");
    await c.page.getByLabel("المبلغ المستلم").fill("7500");
    await c.page.getByRole("button", { name: "أكمل البيع" }).click();
    await expect(c.page.getByRole("dialog")).toHaveCount(0);
    await expect(c.page.getByTestId("pos-last-sale")).toContainText("تم البيع");
    // back online: the sale is uploaded and posted with the tapped item, the typed quantity and the list price
    await c.context.setOffline(false);
    await expect(c.page.getByText("متصل", { exact: true })).toBeVisible({ timeout: 90_000 });
    const item = must(await w.owner.from("items").select("id").eq("company_id", w.companyId).eq("code", w.loose.code).single(), "item") as { id: string };
    const invoices = must(await w.owner.from("sales_invoices").select("id,status").eq("company_id", w.companyId).eq("terminal_id", w.terminalId), "invoices") as { id: string; status: string }[];
    expect(invoices).toHaveLength(1);
    expect(invoices[0].status).toBe("posted");
    const lines = must(await w.owner.from("sales_invoice_lines").select("item_id,qty,unit_price,list_price").eq("invoice_id", invoices[0].id), "lines") as
      { item_id: string; qty: number | string; unit_price: number | string; list_price: number | string | null }[];
    expect(lines.map((l) => ({ item: l.item_id, qty: Number(l.qty), price: Number(l.unit_price), list: Number(l.list_price) })))
      .toEqual([{ item: item.id, qty: 3, price: 2500, list: 2500 }]);
    const issues = must(await w.owner.from("sync_issues").select("id").eq("company_id", w.companyId), "issues") as unknown[];
    expect(issues).toHaveLength(0);
    await c.context.close();
  });

  test("O41: hand over = close the shift, upload, sign out; offline it waits (nav N4b)", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const c = await cashier(page, browser, w);
    await startSelling(c.page, w);
    // no «تبديل الكاشير» any more: the one way out is the hand-over
    await expect(c.page.getByRole("button", { name: "تبديل الكاشير" })).toHaveCount(0);
    await c.context.setOffline(true);
    await sellOne(c.page, w);
    await c.page.getByRole("button", { name: "سلّم الوردية / خروج" }).click();
    const dlg = c.page.getByRole("dialog", { name: "تسليم الوردية والخروج" });
    await expect(dlg.getByText(/التسليم يحتاج اتصالاً بالإنترنت/)).toBeVisible({ timeout: 15_000 });
    await expect(dlg.getByRole("button", { name: "اخرج" })).toHaveCount(0);
    await dlg.getByRole("button", { name: "ارجع إلى البيع" }).first().click();
    await c.context.setOffline(false);
    await c.page.getByRole("button", { name: "سلّم الوردية / خروج" }).click();
    // first the shift: count the drawer, close, the Z report, then back to the hand-over
    await dlg.getByRole("button", { name: "أقفل الوردية" }).click();
    const close = c.page.getByRole("dialog", { name: "إقفال الوردية" });
    await close.getByLabel("النقدية المعدودة في الدرج").fill("15000");
    await close.getByRole("button", { name: "أقفل الوردية" }).click();
    await c.page.getByRole("button", { name: "تم" }).first().click();
    // then the upload, then «اخرج» once nothing is left
    await expect(dlg.getByText("أُقفلت الوردية ورُفعت كل المبيعات. يمكنك الخروج الآن.")).toBeVisible({ timeout: 60_000 });
    await dlg.getByRole("button", { name: "اخرج" }).click();
    await expect(c.page).toHaveURL(new RegExp(`/login\\?next=${encodeURIComponent(`/pos/${w.terminalId}`)}`), { timeout: 20_000 });
    const shifts = must(await w.owner.from("pos_shifts").select("status").eq("terminal_id", w.terminalId), "shifts") as { status: string }[];
    expect(shifts.map((x) => x.status)).toEqual(["closed"]);
    await c.context.close();
  });

  test("O41 round 1: A sells offline, hands over, B signs in on the same browser: A's sales post under A before B sells", async ({ page, browser }) => {
    test.setTimeout(300_000);
    const w = await world(page);
    const c = await cashier(page, browser, w);
    await startSelling(c.page, w);
    await c.context.setOffline(true);
    await sellOne(c.page, w);
    await sellOne(c.page, w);
    await c.context.setOffline(false);
    // the hand-over (D1): close the shift, upload, sign out
    await c.page.getByRole("button", { name: "سلّم الوردية / خروج" }).click();
    const dlg = c.page.getByRole("dialog", { name: "تسليم الوردية والخروج" });
    await dlg.getByRole("button", { name: "أقفل الوردية" }).click();
    const close = c.page.getByRole("dialog", { name: "إقفال الوردية" });
    await close.getByLabel("النقدية المعدودة في الدرج").fill("20000");
    await close.getByRole("button", { name: "أقفل الوردية" }).click();
    await c.page.getByRole("button", { name: "تم" }).first().click();
    await expect(dlg.getByText("أُقفلت الوردية ورُفعت كل المبيعات. يمكنك الخروج الآن.")).toBeVisible({ timeout: 60_000 });
    await dlg.getByRole("button", { name: "اخرج" }).click();
    await expect(c.page).toHaveURL(/\/login\?next=/, { timeout: 20_000 });
    // A's documents are on the server, under A, before B does anything
    const cashierMember = must(await w.owner.from("company_members").select("id").eq("company_id", w.companyId).eq("role", "cashier").single(), "member") as { id: string };
    const sold = must(await w.owner.from("sales_invoices").select("cashier_member_id").eq("company_id", w.companyId).eq("terminal_id", w.terminalId), "invoices") as { cashier_member_id: string }[];
    expect(sold).toHaveLength(2);
    expect(new Set(sold.map((x) => x.cashier_member_id))).toEqual(new Set([cashierMember.id]));
    const issues = must(await w.owner.from("sync_issues").select("id").eq("company_id", w.companyId), "issues") as unknown[];
    expect(issues).toHaveLength(0);
    // B (the owner) signs in on the same browser and is sent back to the till: it waits for the server to name B, never shows A
    await c.page.getByLabel("البريد الإلكتروني").fill(w.ownerEmail);
    await c.page.getByLabel("كلمة المرور").fill(PASSWORD);
    await c.page.getByRole("button", { name: "ادخل" }).click();
    await expect(c.page.getByRole("heading", { name: "افتح شاشة البيع" })).toBeVisible({ timeout: 30_000 });
    await expect(c.page.getByText(/الحساب المسجّل على هذا الجهاز:/)).toBeVisible();
    await c.page.getByLabel("رمز نقطة البيع (PIN)", { exact: true }).fill(OWNER_PIN);
    await c.page.getByRole("button", { name: "ابدأ البيع" }).click();
    await c.page.getByLabel("النقدية الافتتاحية في الدرج").fill("0");
    await c.page.getByRole("button", { name: "افتح الوردية" }).click();
    // B's shift is open when the till puts the focus back on its scan field (as startSelling waits for A)
    await expect(c.page.getByLabel(SCAN)).toBeFocused({ timeout: 30_000 });
    await sellOne(c.page, w);
    await expect(c.page.getByText("متصل", { exact: true })).toBeVisible({ timeout: 30_000 });
    const after = must(await w.owner.from("sales_invoices").select("cashier_member_id").eq("company_id", w.companyId).eq("terminal_id", w.terminalId), "invoices") as { cashier_member_id: string }[];
    expect(after).toHaveLength(3);
    expect(after.filter((x) => x.cashier_member_id === cashierMember.id)).toHaveLength(2);
    await c.context.close();
  });

  // T010 (fix round 4, item 9): a till whose session is closed from elsewhere, with sales it has not uploaded. `how`: the same account joins another company in another
  // browser (a new password, every other session out), or is signed out everywhere.
  for (const how of ["a join", "a sign-out everywhere"] as const) {
    test(`T010: the till's session is closed by ${how} while it holds unsent sales: every sale stays, it says that it must sign in again, and all go up afterwards, once each`, async ({ page, browser }) => {
      test.setTimeout(300_000);
      const w = await world(page);
      const c = await cashier(page, browser, w);
      await startSelling(c.page, w);
      await sellOne(c.page, w);
      await expect(c.page.getByText("متصل", { exact: true })).toBeVisible({ timeout: 30_000 });
      await c.context.setOffline(true);
      for (let k = 0; k < 3; k++) await sellOne(c.page, w);
      await expect(c.page.getByText("بدون اتصال — 3 فواتير في الانتظار")).toBeVisible();

      let password = PASSWORD;
      if (how === "a join") {
        // the owner of a second company invites the cashier's address
        const page2 = await (await browser.newContext()).newPage();
        const w2 = await world(page2);
        await page2.goto(`/${w2.companyId}/settings/members`);
        await page2.getByLabel("البريد الإلكتروني").fill(c.email);
        await page2.getByLabel("الدور").selectOption("cashier");
        await page2.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
        await page2.getByRole("button", { name: "أرسل الدعوة" }).click();
        const link = await page2.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
        const phone = await (await browser.newContext()).newPage();
        await phone.goto(link);
        await phone.getByRole("button", { name: "أرسل لي الرمز" }).click();
        await phone.getByLabel("الرمز الذي في الرسالة").fill(codeIn(await newestMail(c.email, 2)));
        await phone.getByRole("button", { name: "أكّد الرمز" }).click();
        await expect(phone.getByText("ومنها جهاز الكاشير", { exact: false })).toBeVisible({ timeout: 20_000 });
        password = `${PASSWORD}-new`;
        await phone.getByLabel("كلمة المرور الجديدة").fill(password);
        await phone.getByRole("button", { name: "انضم", exact: true }).click();
        await phone.waitForURL((u) => u.pathname === `/${w2.companyId}`, { timeout: 30_000 });
      } else {
        expect((await (await signIn(c.email)).auth.signOut({ scope: "global" })).error).toBeNull();
      }

      const serverCount = async () => (must(await w.owner.from("sales_invoices").select("id").eq("company_id", w.companyId).eq("terminal_id", w.terminalId), "invoices") as unknown[]).length;
      /** what the device itself holds (IndexedDB), not what the screen says */
      const unsent = () => c.page.evaluate(async () => {
        let n = 0;
        for (const { name } of await indexedDB.databases()) {
          const db = await new Promise<IDBDatabase>((ok, no) => { const q = indexedDB.open(name!); q.onsuccess = () => ok(q.result); q.onerror = () => no(q.error); });
          if (db.objectStoreNames.contains("outbox")) {
            const rows = await new Promise<{ kind: string; status: string }[]>((ok, no) => { const q = db.transaction("outbox").objectStore("outbox").getAll(); q.onsuccess = () => ok(q.result); q.onerror = () => no(q.error); });
            n += rows.filter((r) => r.kind === "invoice" && r.status !== "synced").length;
          }
          db.close();
        }
        return n;
      });
      expect(await unsent()).toBe(3);
      await c.context.setOffline(false);
      // it says so, plainly, and what it holds is still there; the page did not leave by itself
      const notice = c.page.getByText("سجّل الدخول", { exact: false }).first();
      await expect(notice).toBeVisible({ timeout: 60_000 });
      await expect(c.page.getByRole("link", { name: "سجّل الدخول من جديد" }).first()).toBeVisible();
      expect(new URL(c.page.url()).pathname).toBe(`/pos/${w.terminalId}`);
      expect(await unsent()).toBe(3);
      expect(await serverCount()).toBe(1);
      // the way back: one sentence on the sign-in page, his password, and the same till
      await c.page.getByRole("link", { name: "سجّل الدخول من جديد" }).first().click();
      await expect(c.page.getByText("أُغلقت جلستك على هذا الجهاز. ادخل من جديد لتكمل.")).toBeVisible({ timeout: 20_000 });
      expect(await unsent()).toBe(3);
      await c.page.getByLabel("البريد الإلكتروني").fill(c.email);
      await c.page.getByLabel("كلمة المرور").fill(password);
      await c.page.getByRole("button", { name: "ادخل" }).click();
      await c.page.waitForURL((u) => u.pathname === `/pos/${w.terminalId}`, { timeout: 30_000 });
      await expect.poll(serverCount, { timeout: 90_000 }).toBe(4);
      await expect.poll(unsent, { timeout: 30_000 }).toBe(0);
      // nothing doubled, refused or left for review; all four his, posted
      const cashierMember = must(await w.owner.from("company_members").select("id").eq("company_id", w.companyId).eq("role", "cashier").single(), "member") as { id: string };
      const sold = must(await w.owner.from("sales_invoices").select("number,status,cashier_member_id").eq("company_id", w.companyId).eq("terminal_id", w.terminalId), "invoices") as { number: string; status: string; cashier_member_id: string }[];
      expect(new Set(sold.map((x) => x.number)).size).toBe(4);
      expect(sold.map((x) => `${x.status}:${x.cashier_member_id === cashierMember.id}`)).toEqual(Array(4).fill("posted:true"));
      expect(must(await w.owner.from("sync_issues").select("id").eq("company_id", w.companyId), "issues") as unknown[]).toHaveLength(0);
      // and he sells on in the shift that was open
      const pin = c.page.getByLabel("رمز نقطة البيع (PIN)", { exact: true });
      await expect(pin.or(c.page.getByLabel(SCAN))).toBeVisible({ timeout: 30_000 });
      if (await pin.isVisible()) { await pin.fill(CASHIER_PIN); await c.page.getByRole("button", { name: "ابدأ البيع" }).click(); }
      await sellOne(c.page, w);
      await expect.poll(serverCount, { timeout: 60_000 }).toBe(5);
      await c.context.close();
    });
  }

  test("O41 round 2: a refused shift open holds the queue: the hand-over offers no exit and says who resolves it", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const c = await cashier(page, browser, w);
    await startSelling(c.page, w);
    await expect(c.page.getByText("متصل", { exact: true })).toBeVisible({ timeout: 30_000 });
    // CI round 2: a device close of a shift a supervisor already closed online is answered «duplicate» by pos_sync (pos_doc_sync finds the
    // shift closed on this terminal), never refused, so it cannot hold the queue. What the server does refuse is an open on a terminal that
    // has an open shift (pos_shift_apply: terminal_id/shift_open): offline, the cashier closes the shift and opens the next one on the device;
    // meanwhile the owner (a supervisor) closes the first shift online and opens one of his own on this terminal
    await c.context.setOffline(true);
    // pos-cashier-ux M5: the shift is closed from the hand-over (offline too: a close needs no connection)
    await c.page.getByRole("button", { name: "سلّم الوردية / خروج" }).click();
    const handOver = c.page.getByRole("dialog", { name: "تسليم الوردية والخروج" });
    await handOver.getByRole("button", { name: "أقفل الوردية" }).click();
    const close = c.page.getByRole("dialog", { name: "إقفال الوردية" });
    await close.getByLabel("النقدية المعدودة في الدرج").fill("10000");
    await close.getByRole("button", { name: "أقفل الوردية" }).click();
    await c.page.getByRole("dialog", { name: "تقرير إقفال الوردية (Z)" }).getByRole("button", { name: "تم" }).last().click();
    // the Z report, then back to the hand-over, then «ارجع إلى البيع»: the open-shift dialog (the shift is closed); its second button is
    // the hand-over (round 2), the only one with that name now (pos-cashier-ux H1: no header close in the till's forms)
    await handOver.getByRole("button", { name: "ارجع إلى البيع" }).first().click();
    const reopen = c.page.getByRole("dialog", { name: "فتح وردية" });
    await expect(reopen).toBeVisible();
    await expect(reopen.getByRole("button", { name: "سلّم الوردية / خروج" })).toBeVisible();
    // M6: the opening cash starts from the count just made
    await expect(reopen.getByLabel("النقدية الافتتاحية في الدرج")).toHaveValue("10000.00");
    await reopen.getByLabel("النقدية الافتتاحية في الدرج").fill("0");
    await reopen.getByRole("button", { name: "افتح الوردية" }).click();
    await expect(c.page.getByLabel(SCAN)).toBeFocused();
    const shift = must(await w.owner.from("pos_shifts").select("id").eq("terminal_id", w.terminalId).eq("status", "open").single(), "shift") as { id: string };
    must(await w.owner.rpc("pos_shift_close", { p_company_id: w.companyId, p_shift_id: shift.id, p_counted_cash: 10000 }), "online close");
    must(await w.owner.rpc("pos_shift_open", { p_company_id: w.companyId, p_terminal_id: w.terminalId, p_opening_cash: 0 }), "online open");
    await c.context.setOffline(false);
    await c.page.getByRole("button", { name: "سلّم الوردية / خروج" }).click();
    const dlg = c.page.getByRole("dialog", { name: "تسليم الوردية والخروج" });
    await expect(dlg.getByText(/رفض الخادم فتح ورديتك أو إقفالها/)).toBeVisible({ timeout: 60_000 });
    await expect(dlg.getByText(/رمز المشرف على هذا الجهاز لا يحلّ ذلك/)).toBeVisible();
    await expect(dlg.getByRole("button", { name: "اخرج" })).toHaveCount(0);
    await expect(dlg.getByRole("button", { name: "تحقق الآن" })).toBeVisible();
    await c.context.close();
  });

  test("a discount above the branch limit asks for a manager's PIN", async ({ page, browser }) => {
    test.setTimeout(180_000);
    const w = await world(page);
    const c = await cashier(page, browser, w);
    await startSelling(c.page, w);
    await c.page.getByLabel(SCAN).fill(w.barcode);
    await c.page.getByLabel(SCAN).press("Enter");
    await c.page.keyboard.press("F4");
    await c.page.getByLabel("نسبة الخصم %").fill("20");
    await c.page.getByRole("button", { name: "طبّق الخصم" }).click();
    const approval = c.page.getByRole("dialog", { name: "موافقة المشرف" });
    await expect(approval).toBeVisible();
    // the only member who may approve: the owner, named by the role (no profile name)
    await expect(approval.getByLabel("المشرف", { exact: true })).toHaveValue(/.+/);
    await expect(approval.getByLabel("المشرف", { exact: true }).locator("option:checked")).toHaveText("المالك");
    await approval.getByLabel("رمز نقطة البيع (PIN)", { exact: true }).fill(OWNER_PIN);
    await approval.getByRole("button", { name: "وافق" }).click();
    await expect(c.page.getByTestId("pos-total")).toHaveText(/4,000\.00/);
    // an approval given on the device is always reviewed by the manager, and the cashier is told so
    await expect(c.page.getByText(/سيراجعه المدير بعد الرفع: الخصم/).first()).toBeVisible();
    await c.page.keyboard.press("F12");
    await c.page.getByRole("button", { name: "أكمل البيع" }).click();
    await expect(c.page.getByText(/تم البيع .* سيراجعه المدير/)).toBeVisible();
    await expect.poll(async () => {
      const r = must(await w.owner.from("sync_issues").select("kind,error_code").eq("company_id", w.companyId).eq("terminal_id", w.terminalId), "issues") as { kind: string }[];
      return r.filter((x) => x.kind === "review").length;
    }, { timeout: 60_000 }).toBe(1);

    // the cashier forgot the PIN: the owner clears it in the members screen, with a confirmation
    await page.goto(`/${w.companyId}/settings/members`);
    await page.getByRole("button", { name: "امسح رمز نقطة البيع" }).first().click();
    await page.getByRole("button", { name: "أكّد" }).click();
    await expect(page.getByText(/مُسح رمز نقطة البيع|لم يكن لهذا العضو رمز نقطة بيع/)).toBeVisible();
  });

  test("a drawer movement names its counter account and uploads in the shift's order", async ({ page, browser }) => {
    test.setTimeout(180_000);
    const w = await world(page);
    const c = await cashier(page, browser, w);
    await startSelling(c.page, w);
    // pos-cashier-ux M4: «سحب» opens the dialog in its mode; the counter accounts are buttons by name, the only one chosen at once
    await c.page.getByRole("button", { name: "سحب", exact: true }).click();
    const dlg = c.page.getByRole("dialog", { name: "سحب من الدرج" });
    const accounts = dlg.getByRole("group", { name: "الحساب المقابل" }).getByRole("button");
    const count = await accounts.count();
    expect(count).toBeGreaterThan(0);
    await dlg.getByLabel("المبلغ", { exact: true }).fill("500");
    if (count > 1) {
      await dlg.getByRole("button", { name: "سجّل السحب" }).click();
      await expect(dlg.getByText("اختر الحساب المقابل لحركة الدرج.")).toBeVisible(); // no movement without a counter account
      await accounts.first().click();
    } else {
      await expect(accounts.first()).toHaveAttribute("aria-pressed", "true");
    }
    await expect(dlg.getByText(/^\d{4} /)).toHaveCount(0); // names only, no account codes on the till
    await dlg.getByRole("button", { name: "سجّل السحب" }).click();
    await expect(c.page.getByText("سُجّلت حركة الدرج.")).toBeVisible();
    await expect.poll(async () => {
      const r = must(await w.owner.from("pos_cash_movements").select("counter_account_id,journal_entry_id").eq("company_id", w.companyId), "movements") as { counter_account_id: string | null }[];
      return r.length === 1 && !!r[0].counter_account_id;
    }, { timeout: 60_000 }).toBe(true);
  });
  // feat/pos-cashier-ux (owner-approved 2026-12-17), against the real server: F12 then Enter, Bankak with its operation number (required),
  // dollars with the change before the sale, the last sale with reprint and WhatsApp, the posted payments, and the dashboard link.
  test("pos-cashier-ux: F12→Enter exact cash, Bankak with its number, dollars with the change preview, the last sale and WhatsApp", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    must(await w.owner.rpc("exchange_rate_set", { p_company_id: w.companyId, p_currency: "USD", p_rate: 2500 }), "exchange_rate_set");
    // a new company has only the main branch's SDG cash box: a Bankak sale posts to an SDG bank box and a dollar sale to a USD cash box
    // of the branch (else the server refuses with cash_account_required); both before the till bootstraps
    const branch = must(await w.owner.from("branches").select("id").eq("company_id", w.companyId).limit(1).single(), "branch") as { id: string };
    must(await w.owner.rpc("cash_account_upsert", { p_company_id: w.companyId, p_cash_account: { kind: "bank", currency: "SDG", branch_id: branch.id, name: "بنكك" } }), "bank box");
    must(await w.owner.rpc("cash_account_upsert", { p_company_id: w.companyId, p_cash_account: { kind: "cash", currency: "USD", branch_id: branch.id, name: "خزينة الدولار" } }), "USD box");
    const c = await cashier(page, browser, w);
    await startSelling(c.page, w);
    const p = c.page;
    // the company dashboard, for the member signed in, in a new tab (the till keeps its sale)
    await expect(p.getByTestId("pos-dashboard")).toHaveAttribute("href", `/${w.companyId}`);
    const sold = p.getByTestId("pos-last-sale");
    const scan = async () => { await p.getByLabel(SCAN).fill(w.barcode); await p.getByLabel(SCAN).press("Enter"); };

    // F12, then Enter: the received amount has the focus; nothing typed = the exact total in cash
    await scan();
    await p.keyboard.press("F12");
    const pay = p.getByRole("dialog", { name: /^الدفع — 5,000\.00 ج\.س$/ });
    await expect(pay.getByLabel("المبلغ المستلم")).toBeFocused();
    await expect(pay.getByRole("button", { name: "إلغاء" })).toHaveCount(1);
    await p.keyboard.press("Enter");
    await expect(pay).toHaveCount(0);
    await expect(sold).toContainText("تم البيع");
    await expect(sold).toContainText(/-000001/);
    await expect(sold.getByRole("button", { name: "أعد الطباعة" })).toBeVisible();
    await expect(sold.getByRole("link", { name: "واتساب" })).toHaveAttribute("href", /^https:\/\/wa\.me\/\?text=.*%2Fshare%2F/);

    // Bankak: the button fills what is owed and asks for its operation number, which is required
    await scan();
    await expect(sold).toHaveCount(0);
    await p.keyboard.press("F12");
    await pay.getByRole("button", { name: "بنكك" }).click();
    await expect(pay.getByLabel("بنكك", { exact: true })).toHaveValue("5000.00");
    await expect(pay.getByLabel("رقم عملية بنكك")).toBeFocused();
    await pay.getByRole("button", { name: "أكمل البيع" }).click();
    await expect(pay.getByText("اكتب رقم عملية بنكك.")).toBeVisible();
    await pay.getByLabel("رقم عملية بنكك").fill("TX778899");
    await pay.getByRole("button", { name: "أكمل البيع" }).click();
    await expect(pay).toHaveCount(0);
    await expect(sold).toContainText(/-000002/);

    // dollars: the rate and what is due in dollars, then the change before the sale ($3 at 2,500 against 5,000: 2,500 back)
    await scan();
    await p.keyboard.press("F12");
    await pay.getByRole("button", { name: "دولار" }).click();
    await expect(pay.getByText(/1 \$ = 2,500\.00 ج\.س · المطلوب بالدولار 2\.00 \$/)).toBeVisible();
    await pay.getByLabel("دولار نقداً (USD)").fill("3");
    await expect(pay.getByTestId("pos-pay-preview")).toContainText("رجّع للزبون");
    await expect(pay.getByTestId("pos-pay-preview")).toContainText("2,500.00");
    await pay.getByRole("button", { name: "أكمل البيع" }).click();
    await expect(sold).toContainText("رجّع للزبون");
    await expect(sold).toContainText("2,500.00");

    // posted as shown: three invoices, the Bankak one with its reference, the dollar one with 2,500 change
    await expect(p.getByText("متصل", { exact: true })).toBeVisible({ timeout: 60_000 });
    await expect.poll(async () => {
      const r = must(await w.owner.from("sales_invoices").select("id").eq("company_id", w.companyId).eq("terminal_id", w.terminalId), "invoices") as unknown[];
      return r.length;
    }, { timeout: 60_000 }).toBe(3);
    const issues = must(await w.owner.from("sync_issues").select("id").eq("company_id", w.companyId), "issues") as unknown[];
    expect(issues).toHaveLength(0);
    const pays = must(await w.owner.from("document_payments").select("method,reference,change_amount,currency,amount")
      .eq("company_id", w.companyId).eq("document_type", "sales_invoice"), "payments") as
      { method: string; reference: string | null; change_amount: number | string; currency: string; amount: number | string }[];
    expect(pays.filter((x) => x.method === "bank").map((x) => x.reference)).toEqual(["TX778899"]);
    const usd = pays.filter((x) => x.method === "cash_usd");
    expect(usd).toHaveLength(1);
    expect({ currency: usd[0].currency, amount: Number(usd[0].amount), change: Number(usd[0].change_amount) }).toEqual({ currency: "USD", amount: 3, change: 2500 });
    await c.context.close();
  });

  // Fix 2026-12-11: on a phone «طباعة» printed the till screen (phones print the top page, not the receipt's frame). On a phone-sized,
  // touch, mobile-UA till the receipt is printed in the page itself: in print media only the receipt shows, the till is hidden, and on
  // screen nothing changes (the scan field keeps the focus). Chromium's emulation: real phone browsers are not run here.
  test("on a phone the receipt is what prints, not the till screen", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const { viewport, userAgent, deviceScaleFactor, isMobile, hasTouch } = devices["Pixel 7"];
    const phone = { viewport, userAgent, deviceScaleFactor, isMobile, hasTouch };
    const c = await cashier(page, browser, w, phone);
    await startSelling(c.page, w);
    await c.page.getByLabel(SCAN).fill(w.barcode);
    await c.page.getByLabel(SCAN).press("Enter");
    await c.page.keyboard.press("F12");
    await c.page.getByLabel("المبلغ المستلم").fill("5000");
    // CI round 1: in the emulated phone a mouse click on «أكمل البيع» kept landing on other fields of the pay dialog (Playwright's hit point
    // and the zoomed mobile viewport disagree; recorded below), so the sale is completed from the keyboard: Enter submits the pay form.
    test.info().annotations.push({ type: "phone viewport", description: JSON.stringify(await c.page.evaluate(() => ({
      innerWidth, scrollWidth: document.documentElement.scrollWidth, scale: visualViewport?.scale ?? null, offsetLeft: visualViewport?.offsetLeft ?? null }))) });
    await c.page.getByLabel("المبلغ المستلم").press("Enter");
    await expect(c.page.getByRole("dialog")).toHaveCount(0);
    await expect(c.page.getByTestId("pos-last-sale")).toContainText("تم البيع");
    await expect.poll(() => c.page.evaluate(() => (window as Window & { __printed?: string[] }).__printed?.length ?? 0)).toBe(1);
    const receipt = await c.page.evaluate(() => (window as Window & { __printed?: string[] }).__printed![0]);
    expect(receipt).toContain("size: 80mm");
    expect(receipt).toMatch(/-000001/);
    await expect(c.page.getByLabel(SCAN)).toBeFocused();
    await expect(c.page.locator("mizan-print")).toBeHidden();
    await c.page.emulateMedia({ media: "print" });
    const shown = await c.page.evaluate(() => {
      const outside: string[] = [];
      const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      while (walk.nextNode()) {
        const el = walk.currentNode.parentElement;
        const text = walk.currentNode.textContent?.trim();
        if (text && el && !el.closest("mizan-print") && el.checkVisibility({ visibilityProperty: true, opacityProperty: false })) outside.push(text);
      }
      const host = document.querySelector("mizan-print");
      return { outside, height: host?.getBoundingClientRect().height ?? 0, text: (host as (Element & { __printRoot?: ShadowRoot }) | null)?.__printRoot?.querySelector("body")?.textContent ?? "" };
    });
    expect(shown.outside).toEqual([]);
    expect(shown.height).toBeGreaterThan(200);
    expect(shown.text).toMatch(/-000001/);
    await expect(c.page.getByLabel(SCAN)).toBeHidden();
    await c.page.emulateMedia({ media: "screen" });
    await expect(c.page.getByLabel(SCAN)).toBeVisible();
    // the next key on the till removes the printed document from the page
    await c.page.getByLabel(SCAN).press("Shift");
    await expect(c.page.locator("mizan-print")).toHaveCount(0);
  });
  // T004 follow-ups Task 6 (Review Focus 2): the owner uploads a logo in the company settings; the till downloads it while online and
  // prints it on a receipt made offline (from the device's copy, a data URL; never a link to storage).
  test("the company logo set in the settings prints on a receipt made offline", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    // a 1x1 PNG
    const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==", "base64");
    await page.goto(`/${w.companyId}/settings/company`);
    await expect(page.getByTestId("company-logo-none")).toBeVisible({ timeout: 20_000 });
    // an SVG is refused before it is sent
    await page.getByLabel("ارفع الشعار").setInputFiles({ name: "logo.svg", mimeType: "image/svg+xml", buffer: Buffer.from("<svg xmlns='http://www.w3.org/2000/svg'/>") });
    await expect(page.getByText(/هذا النوع غير مقبول/)).toBeVisible();
    await page.getByLabel("ارفع الشعار").setInputFiles({ name: "logo.png", mimeType: "image/png", buffer: png });
    await expect(page.getByText(/حُفظ الشعار/)).toBeVisible({ timeout: 20_000 });
    await expect(page.getByTestId("company-logo-preview")).toBeVisible({ timeout: 20_000 });
    const company = must(await w.owner.from("companies").select("logo_path,settings").eq("id", w.companyId).single(), "company") as { logo_path: string | null; settings: Record<string, unknown> };
    expect(company.logo_path).toMatch(new RegExp(`^${w.companyId}/logo/[0-9a-f-]{36}\\.png$`));
    expect(company.settings).not.toHaveProperty("logo_path");

    const c = await cashier(page, browser, w);
    await startSelling(c.page, w);
    // the till keeps its copy (meta "logo" in the device database) once the bootstrap named it
    await expect.poll(() => c.page.evaluate((companyId) => new Promise<string | null>((resolve) => {
      const open = indexedDB.open(`mizan-pos-${companyId}`);
      open.onerror = () => resolve(null);
      open.onsuccess = () => {
        const get = open.result.transaction("meta").objectStore("meta").get("logo");
        get.onsuccess = () => { resolve((get.result?.value?.dataUrl as string | undefined) ?? null); open.result.close(); };
        get.onerror = () => { resolve(null); open.result.close(); };
      };
    }), w.companyId), { timeout: 30_000 }).toMatch(/^data:image\/png;base64,/);

    await c.context.setOffline(true);
    await sellOne(c.page, w);
    await expect.poll(() => c.page.evaluate(() => (window as Window & { __printed?: string[] }).__printed?.length ?? 0)).toBe(1);
    const receipt = await c.page.evaluate(() => (window as Window & { __printed?: string[] }).__printed![0]);
    const doc = await c.page.evaluate((html) => {
      const d = new DOMParser().parseFromString(html, "text/html");
      return [...d.querySelectorAll("img")].map((i) => i.getAttribute("src") ?? "");
    }, receipt);
    expect(doc).toHaveLength(1);
    expect(doc[0]).toMatch(/^data:image\/png;base64,/);
    await c.context.setOffline(false);
  });

  test("T009: the items' pictures are the device's own, offline too, with a placeholder for the rest; a price below the lowest asks for the supervisor's PIN", async ({ page, browser }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const itemOf = async (name: string) => must(await w.owner.from("items").select("id").eq("company_id", w.companyId).eq("name_ar", name).single(), "item") as { id: string };
    const rice = await itemOf(w.itemName), bread = await itemOf(w.loose.name);
    // a picture drawn here, for the rice; the bread's is named by the item and never arrives (its object is replaced by what is no picture)
    const draw = (side: number) => page.evaluate((n) => {
      const el = document.createElement("canvas");
      el.width = n; el.height = n;
      const g = el.getContext("2d")!;
      g.fillStyle = "#1f6f78"; g.fillRect(0, 0, n, n);
      return el.toDataURL("image/png").split(",")[1];
    }, side);
    const put = async (item: string, bytes: Buffer) => {
      const path = `${w.companyId}/items/${item}/${crypto.randomUUID()}.png`;
      must(await w.owner.storage.from("item-images").upload(path, bytes, { contentType: "image/png" }), "upload");
      return path;
    };
    const thumb = await put(rice.id, Buffer.from(await draw(96), "base64"));
    must(await w.owner.rpc("item_upsert", { p_company_id: w.companyId, p_item: { id: rice.id, image_path: await put(rice.id, Buffer.from(await draw(300), "base64")), thumb_path: thumb } }), "rice");
    const noPicture = Buffer.from("this is not a picture"), broken = await put(bread.id, noPicture);
    must(await w.owner.rpc("item_upsert", { p_company_id: w.companyId, p_item: { id: bread.id, image_path: await put(bread.id, noPicture), thumb_path: broken, min_sale_price: 2600 } }), "bread"); // its price is 2,500

    const c = await cashier(page, browser, w);
    await startSelling(c.page, w);
    const picture = (name: string) => c.page.getByRole("group", { name: "الأصناف", exact: true }).getByRole("button", { name: new RegExp(name) }).first().getByTestId("pos-card-picture");
    await expect(picture(w.itemName)).toHaveAttribute("data-state", "image", { timeout: 30_000 });
    await expect(picture(w.itemName).locator("img")).toHaveAttribute("src", /^data:image\/png;base64,/);
    await expect(picture(w.loose.name)).toHaveAttribute("data-state", "none");

    // offline, after a reload: the picture is still there, and the sale is the same with or without one
    await c.context.setOffline(true);
    await c.page.reload();
    await expect(c.page.getByLabel(SCAN)).toBeVisible({ timeout: 30_000 });
    await expect(picture(w.itemName)).toHaveAttribute("data-state", "image", { timeout: 15_000 });
    await expect(picture(w.loose.name)).toHaveAttribute("data-state", "none");
    await sellOne(c.page, w);
    await c.page.getByRole("group", { name: "الأصناف", exact: true }).getByRole("button", { name: new RegExp(w.loose.name) }).first().click();
    await expect(c.page.getByTestId("pos-line-warn")).toContainText("2,600.00", { timeout: 15_000 });
    await c.page.keyboard.press("F12");
    await c.page.getByLabel("المبلغ المستلم").fill("2500");
    await c.page.getByRole("button", { name: "أكمل البيع" }).click();
    const ask = c.page.getByRole("dialog", { name: "موافقة المشرف على البيع بأقل من أدنى سعر" });
    await expect(ask).toContainText("وأدنى سعر له 2,600.00");
    await ask.getByLabel("رمز نقطة البيع (PIN)", { exact: true }).fill(OWNER_PIN);
    await ask.getByRole("button", { name: "وافق" }).click();
    await expect(c.page.getByTestId("pos-last-sale")).toContainText("تم البيع");

    await c.context.setOffline(false);
    const posted = async () => (must(await w.owner.from("sales_invoices").select("status,total").eq("company_id", w.companyId).eq("terminal_id", w.terminalId).order("total"), "invoices") as { status: string; total: number }[]).map((x) => `${x.status} ${x.total}`);
    await expect.poll(posted, { timeout: 60_000 }).toEqual(["posted 2500", "posted 5000"]);
    const issues = must(await w.owner.from("sync_issues").select("kind,error_code").eq("company_id", w.companyId).eq("terminal_id", w.terminalId), "issues") as { kind: string; error_code: string }[];
    expect(issues).toEqual([{ kind: "review", error_code: "MIN_PRICE_DEVICE_APPROVED" }]);
    await c.context.close();
  });
});
