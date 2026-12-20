import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { devices, expect, test } from "@playwright/test";
import type { Browser, BrowserContextOptions, Page } from "@playwright/test";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T007 Task 3 (T7-A1 / A4 / A5, Review Focus 4), against a real database (CI: local stack, E2E_REQUIRE_SUPABASE=1; elsewhere it names why
// it skips). A document keeps its seller as it was when it was issued:
// - an office sales invoice and a till sale made BEFORE the owner fills the company profile: their share links and the till's reprint keep
//   printing the company name only after the profile is filled;
// - a till sale made AFTER it carries the identity, on the paper and on its share link, and a later change of the profile changes neither.
// The till runs on a desktop and on an emulated phone. The device keeps the seller on its local invoice (printedSeller, never uploaded).
const PASSWORD = "E2e-pass-" + Date.now();
const OWNER_PIN = "4826";
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};
const SCAN = "امسح الباركود أو ابحث عن صنف (F1)";
const COMPANY = "بقالة النيل";
const FIRST = { legal_name: "شركة النيل للتجارة المحدودة", tax_number: "300-E2E-FIRST", commercial_registration: "CR-E2E-1" };
const LATER = { legal_name: "شركة النيل الجديدة", tax_number: "300-E2E-LATER", commercial_registration: "CR-E2E-2" };

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};

type World = { companyId: string; terminalId: string; owner: SupabaseClient; email: string; barcode: string; itemName: string; officeToken: string };

/** An owner whose company profile is EMPTY, an item with a barcode and stock, an approved terminal, the owner's POS PIN, and a posted office sales invoice shared by link. */
async function world(page: Page): Promise<World> {
  const email = testEmail("seller-owner");
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  await page.getByLabel("اسم الشركة").fill(COMPANY);
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  const companyId = page.url().split("/").pop()!;
  const owner = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await owner.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  must(await owner.rpc("pos_pin_set", { p_company_id: companyId, p_pin: OWNER_PIN }), "pos_pin_set");
  const wh = must(await owner.from("warehouses").select("id,code,branch_id").eq("company_id", companyId).eq("kind", "normal").single(), "warehouse") as { id: string; code: string; branch_id: string };
  const unit = must(await owner.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await owner.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).single(), "price list") as { id: string };
  const code = `SEL${stamp().slice(-6)}`;
  const barcode = `629${stamp().slice(-10)}`;
  const itemName = "أرز النيل 1 كيلو";
  const item = must(await owner.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code, name_ar: itemName, kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1, barcodes: [barcode] }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }],
  } }), "item_upsert") as { id: string };
  must(await owner.rpc("opening_stock_apply", { p_company_id: companyId, p_rows: [{ warehouse_code: wh.code, item_code: code, unit: "حبة", qty: "100", unit_cost: "3000" }] }), "opening");
  const reg = must(await owner.rpc("terminal_register", { p_company_id: companyId, p_branch_id: wh.branch_id, p_name: "الكاشير 1", p_fingerprint: `fp-${stamp()}` }), "terminal_register") as { id: string };
  must(await owner.rpc("terminal_approve", { p_company_id: companyId, p_terminal_id: reg.id }), "terminal_approve");
  // the office sales invoice, issued before the profile is filled
  const iu = must(await owner.from("item_units").select("id").eq("company_id", companyId).eq("item_id", item.id).single(), "item unit") as { id: string };
  const sale = must(await owner.rpc("sales_invoice_save_draft", { p_company_id: companyId, p_invoice: {
    request_id: crypto.randomUUID(), warehouse_id: wh.id, lines: [{ item_id: item.id, item_unit_id: iu.id, qty: 1, unit_price: 5000 }],
    payments: [{ method: "cash", amount: 5000, currency: "SDG" }],
  } }), "sale draft") as { id: string };
  must(await owner.rpc("sales_invoice_post", { p_company_id: companyId, p_invoice_id: sale.id }), "sale post");
  const officeToken = must(await owner.rpc("share_link_create", { p_company_id: companyId, p_doc_type: "sales_invoice", p_doc_id: sale.id }), "share_link_create") as string;
  return { companyId, terminalId: reg.id, owner, email, barcode, itemName, officeToken };
}

/** The owner's till in a context of its own (desktop or phone), every print() recorded instead of opening the dialog. */
async function till(browser: Browser, w: World, options: BrowserContextOptions) {
  const context = await browser.newContext(options);
  await context.addInitScript(() => {
    const attach = Element.prototype.attachShadow;
    Element.prototype.attachShadow = function (this: Element, init: ShadowRootInit) {
      const root = attach.call(this, init);
      if (this.localName === "mizan-print") Object.defineProperty(this, "__printRoot", { value: root });
      return root;
    };
  });
  await context.addInitScript(() => {
    window.print = () => {
      const top = window.top as Window & { __printed?: string[] };
      const root = (document.querySelector("mizan-print") as (Element & { __printRoot?: ShadowRoot }) | null)?.__printRoot;
      top.__printed = [...(top.__printed ?? []), root ? root.innerHTML : document.documentElement.outerHTML];
    };
  });
  const page = await context.newPage();
  await page.goto("/login");
  await page.getByLabel("البريد الإلكتروني").fill(w.email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "ادخل" }).click();
  await expect(page).toHaveURL(new RegExp(`/${w.companyId}`), { timeout: 20_000 });
  await page.goto(`/pos/${w.terminalId}?company=${w.companyId}`);
  await expect(page.getByRole("heading", { name: "افتح شاشة البيع" })).toBeVisible({ timeout: 30_000 });
  await page.evaluate(async () => { await navigator.serviceWorker.ready; });
  await page.getByLabel("رمز نقطة البيع (PIN)", { exact: true }).fill(OWNER_PIN);
  await page.getByRole("button", { name: "ابدأ البيع" }).click();
  await page.getByLabel("النقدية الافتتاحية في الدرج").fill("10000");
  await page.getByRole("button", { name: "افتح الوردية" }).click();
  await expect(page.getByLabel(SCAN)).toBeVisible();
  // the shift's open asked for a delta (events.ts: at most one a minute); the next one is due a minute after this
  return { context, page, lastRefresh: Date.now() };
}

const printed = (page: Page) => page.evaluate(() => (window as Window & { __printed?: string[] }).__printed ?? []);

/** One sale of the item, paid 5,000 in cash (Enter submits the pay form: the phone's taps miss in the zoomed viewport, pos-offline.spec). */
async function sellOne(page: Page, w: World): Promise<string> {
  const before = (await printed(page)).length;
  await expect(page.getByRole("dialog")).toHaveCount(0, { timeout: 30_000 });
  await page.getByLabel(SCAN).fill(w.barcode);
  await page.getByLabel(SCAN).press("Enter");
  await expect(page.getByLabel(`كمية ${w.itemName}`, { exact: true })).toBeVisible({ timeout: 15_000 });
  await page.keyboard.press("F12");
  await page.getByLabel("المبلغ المستلم").fill("5000");
  await page.getByLabel("المبلغ المستلم").press("Enter");
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await expect(page.getByTestId("pos-last-sale")).toContainText("تم البيع");
  await expect.poll(async () => (await printed(page)).length).toBe(before + 1);
  return (await printed(page))[before];
}

/** What the device keeps in its outbox for its invoices: their share tokens, and whether each kept a seller. */
const deviceInvoices = (page: Page, companyId: string) => page.evaluate((id) => new Promise<{ token: string; seller: unknown }[]>((resolve) => {
  const open = indexedDB.open(`mizan-pos-${id}`);
  open.onerror = () => resolve([]);
  open.onsuccess = () => {
    const all = open.result.transaction("outbox").objectStore("outbox").getAll();
    all.onsuccess = () => {
      resolve((all.result as { kind: string; doc: { share_token: string; printedSeller?: unknown } }[])
        .filter((r) => r.kind === "invoice").map((r) => ({ token: r.doc.share_token, seller: r.doc.printedSeller ?? null })));
      open.result.close();
    };
    all.onerror = () => { resolve([]); open.result.close(); };
  };
}), companyId);

/** The company's tax number in the device's cache (meta "company"), as the last bootstrap / delta delivered it. */
const cachedTax = (page: Page, companyId: string) => page.evaluate((id) => new Promise<string | null>((resolve) => {
  const open = indexedDB.open(`mizan-pos-${id}`);
  open.onerror = () => resolve(null);
  open.onsuccess = () => {
    const get = open.result.transaction("meta").objectStore("meta").get("company");
    get.onsuccess = () => { resolve((get.result?.value?.tax_number as string | null | undefined) ?? null); open.result.close(); };
    get.onerror = () => { resolve(null); open.result.close(); };
  };
}), companyId);

/**
 * The till learns the profile through ONE delta: the network coming back asks for one, at most once a minute (events.ts), so the test
 * waits out the minute since the last request it caused, takes the network away and back once, and waits for the cache. Not a reload:
 * the reprint button lives in the page's memory (the last sale).
 */
async function tillLearns(t: Awaited<ReturnType<typeof till>>, companyId: string, tax: string) {
  const wait = t.lastRefresh + 61_000 - Date.now();
  if (wait > 0) await t.page.waitForTimeout(wait);
  await t.context.setOffline(true);
  await t.context.setOffline(false);
  t.lastRefresh = Date.now();
  await expect.poll(() => cachedTax(t.page, companyId), { timeout: 30_000 }).toBe(tax);
}

/** Every uploaded invoice of the terminal (the server posts the till's queue after each sale while online). */
async function uploaded(w: World, n: number) {
  await expect.poll(async () => {
    const rows = must(await w.owner.from("sales_invoices").select("id").eq("company_id", w.companyId).eq("terminal_id", w.terminalId), "invoices") as { id: string }[];
    return rows.length;
  }, { timeout: 60_000 }).toBe(n);
}

/** The public page of a share link, opened with no session, once it shows `seller` (the name the document was issued under). */
async function shared(browser: Browser, token: string, options: BrowserContextOptions, seller: string): Promise<string> {
  const context = await browser.newContext(options);
  const page = await context.newPage();
  await page.goto(`/share/${token}`);
  await expect(page.getByText(seller).first()).toBeVisible({ timeout: 20_000 });
  await expect(page.getByText("تعذّر عرض المستند الآن")).toHaveCount(0);
  const text = await page.locator("body").innerText();
  await context.close();
  return text;
}

const { viewport, userAgent, deviceScaleFactor, isMobile, hasTouch } = devices["Pixel 7"];
const VARIANTS: { name: string; options: BrowserContextOptions }[] = [
  { name: "desktop", options: {} },
  { name: "phone", options: { viewport, userAgent, deviceScaleFactor, isMobile, hasTouch } },
];

test.describe("the seller as it was when the document was issued (T7-A1)", () => {
  for (const v of VARIANTS) {
    test(`${v.name}: documents issued before the profile keep the name only; one after it keeps that profile`, async ({ page, browser }) => {
      test.skip(skipReason !== null, skipReason ?? "");
      test.setTimeout(480_000);
      const w = await world(page);
      const t = await till(browser, w, v.options);

      // 1. a till sale before the profile is filled: the paper has the name only
      const first = await sellOne(t.page, w);
      expect(first).toContain(`<h1>${COMPANY}</h1>`);
      await uploaded(w, 1);
      const [tillBefore] = await deviceInvoices(t.page, w.companyId);
      expect(tillBefore.seller).toMatchObject({ name: COMPANY, tax_number: null, legal_name: null });

      // 2. the owner fills the profile
      must(await w.owner.rpc("company_profile_update", { p_company_id: w.companyId, p_profile: FIRST }), "profile (first)");
      await tillLearns(t, w.companyId, FIRST.tax_number);

      // 3. the share links and the reprint of the earlier documents do not change
      for (const token of [w.officeToken, tillBefore.token]) {
        const text = await shared(browser, token, v.options, COMPANY);
        expect(text).toContain(COMPANY);
        for (const x of [FIRST.tax_number, FIRST.legal_name, FIRST.commercial_registration]) expect(text).not.toContain(x);
      }
      await t.page.getByTestId("pos-last-sale").getByRole("button", { name: "أعد الطباعة", exact: true }).click();
      await expect.poll(async () => (await printed(t.page)).length).toBe(2);
      const reprint = (await printed(t.page))[1];
      expect(reprint).toContain(`<h1>${COMPANY}</h1>`);
      for (const x of [FIRST.tax_number, FIRST.legal_name, FIRST.commercial_registration]) expect(reprint).not.toContain(x);

      // 4. a sale after the profile carries it (paper and share link); the buyer-free paper shows the seller's «الرقم الضريبي»
      const second = await sellOne(t.page, w);
      expect(second).toContain(`<h1>${FIRST.legal_name}</h1>`);
      expect(second).toContain(`الرقم الضريبي: <bdi>${FIRST.tax_number}</bdi>`);
      await uploaded(w, 2);
      const after = (await deviceInvoices(t.page, w.companyId)).find((x) => x.token !== tillBefore.token)!;
      expect(after.seller).toMatchObject({ name: COMPANY, ...FIRST });

      // 5. the profile changes again: neither the reprint nor the share link of that sale changes
      must(await w.owner.rpc("company_profile_update", { p_company_id: w.companyId, p_profile: LATER }), "profile (later)");
      await tillLearns(t, w.companyId, LATER.tax_number);
      await t.page.getByTestId("pos-last-sale").getByRole("button", { name: "أعد الطباعة", exact: true }).click();
      await expect.poll(async () => (await printed(t.page)).length).toBe(4);
      const again = (await printed(t.page))[3];
      expect(again).toContain(`<h1>${FIRST.legal_name}</h1>`);
      expect(again).toContain(FIRST.tax_number);
      for (const x of [LATER.tax_number, LATER.legal_name, LATER.commercial_registration]) expect(again).not.toContain(x);
      const text = await shared(browser, after.token, v.options, FIRST.legal_name);
      expect(text).toContain(FIRST.tax_number);
      for (const x of [LATER.tax_number, LATER.legal_name]) expect(text).not.toContain(x);
      // and the first share links still show the name only
      for (const x of [LATER.tax_number, FIRST.tax_number]) expect(await shared(browser, w.officeToken, v.options, COMPANY)).not.toContain(x);

      await t.context.close();
    });
  }
});
