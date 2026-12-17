import { mkdirSync } from "node:fs";
import { createClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// Purchases on a phone (T005 Task 11; the pos-print lesson: every printable document is tested in phone emulation). The purchase order the
// supplier receives and the supplier's statement are printed from a 390 px screen: in print media the document is there and the app's
// chrome (menu, buttons, filters) is not, and Chrome's own print pipeline (page.pdf) gives A4 pages. Screenshots of the purchase screens
// at 390 px and 1280 px are kept under test-results/purchases for review. Written for CI; not run locally.
const DIR = process.env.PRINT_OUT_DIR ? `${process.env.PRINT_OUT_DIR}/purchases` : "test-results/purchases";
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const PHONE = { width: 390, height: 844 };
const DESKTOP = { width: 1280, height: 800 };

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
  mkdirSync(DIR, { recursive: true });
});

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};

/** An owner whose company has a supplier with a posted invoice (so a statement with lines) and a sent purchase order. */
async function world(page: Page) {
  const [local, domain] = E2E_EMAIL.split("@");
  const email = `${local}+e2e-purphone${stamp()}@${domain}`;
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
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  if ((await db.auth.signInWithPassword({ email, password: PASSWORD })).error) throw new Error("fixture sign-in");
  const wh = must(await db.from("warehouses").select("id").eq("company_id", companyId).eq("kind", "normal").single(), "warehouse") as { id: string };
  const unit = must(await db.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const code = `PPH${stamp().slice(-6)}`;
  const item = must(await db.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code, name_ar: "دقيق سيقا 25 كيلو", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false, units: [{ unit_id: unit.id, factor: 1 }],
  } }), "item") as { id: string };
  const sup = must(await db.rpc("supplier_upsert", { p_company_id: companyId, p_supplier: { name: "مطاحن سيقا", phone: "0912333444" } }), "supplier") as { id: string };
  const draft = must(await db.rpc("purchase_invoice_save_draft", { p_company_id: companyId, p_invoice: {
    request_id: crypto.randomUUID(), warehouse_id: wh.id, supplier_id: sup.id, supplier_invoice_no: "SG-1", lines: [{ item_id: item.id, unit_id: unit.id, qty: 20, unit_cost: 18000 }],
  } }), "draft") as { id: string };
  must(await db.rpc("purchase_invoice_post", { p_company_id: companyId, p_invoice_id: draft.id, p_request_id: crypto.randomUUID() }), "post");
  const order = must(await db.rpc("purchase_order_save", { p_company_id: companyId, p_order: {
    request_id: crypto.randomUUID(), warehouse_id: wh.id, supplier_id: sup.id, status: "sent", notes: "التسليم صباحاً من فضلك",
    lines: [{ item_id: item.id, unit_id: unit.id, qty: 40, unit_cost: 18500 }],
  } }), "order") as { id: string; number: string };
  // share_link_create answers the token itself (text), as salesService.shareToken reads it
  const token = must(await db.rpc("share_link_create", { p_company_id: companyId, p_doc_type: "purchase_order", p_doc_id: order.id }), "share") as unknown as string;
  return { companyId, supplierId: sup.id, invoiceId: draft.id, order, token: String(token) };
}

/** In print media: the document's heading is visible and the app's chrome (menu, buttons) is not. */
async function printsDocumentOnly(page: Page, heading: RegExp) {
  await page.emulateMedia({ media: "print" });
  await expect(page.getByRole("heading", { name: heading })).toBeVisible();
  await expect(page.getByRole("button", { name: /اطبع/ })).toBeHidden();
  await expect(page.getByRole("navigation", { name: /القائمة/ })).toHaveCount(0);
  await page.emulateMedia({ media: "screen" });
}

test.describe("purchases on a phone", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("the purchase order the supplier receives prints from a phone: the items and quantities, no price, A4 pages", async ({ page, browser }) => {
    const w = await world(page);
    const phone = await (await browser.newContext({ viewport: PHONE, isMobile: true, hasTouch: true })).newPage();
    await phone.goto(`/share/${w.token}`);
    await expect(phone.getByRole("heading", { name: new RegExp(`أمر شراء ${w.order.number}`) })).toBeVisible();
    await expect(phone.getByTestId("shared-qty-1")).toHaveText("40");
    await expect(phone.getByText("18,500")).toHaveCount(0);
    await expect(phone.getByText("التسليم صباحاً من فضلك")).toBeVisible();
    await phone.screenshot({ path: `${DIR}/shared-order-390.png`, fullPage: true });
    await printsDocumentOnly(phone, new RegExp(`أمر شراء ${w.order.number}`));
    const pdf = await phone.pdf({ format: "A4", printBackground: true, path: `${DIR}/shared-order-phone.pdf` });
    expect(pdf.byteLength).toBeGreaterThan(1000);
  });

  test("the supplier statement prints from a phone, and the purchase screens fit 390 px and 1280 px", async ({ page }) => {
    test.setTimeout(180_000);
    const w = await world(page);
    await page.setViewportSize(PHONE);
    // from the dashboard to the supplier's statement (the owner's navigation rule)
    await page.goto(`/${w.companyId}`);
    await page.getByRole("button", { name: /القائمة/ }).first().click().catch(() => undefined);
    await page.getByRole("link", { name: "المشتريات", exact: true }).filter({ visible: true }).first().click();
    // the hub's card, once the hub is shown (the closing drawer may still show its «الموردون» sublink for a moment)
    await expect(page.getByRole("heading", { name: "المشتريات", exact: true, level: 1 })).toBeVisible({ timeout: 20_000 });
    await page.getByRole("main").getByRole("navigation", { name: "المشتريات", exact: true }).getByRole("link", { name: /^الموردون/ }).first().click();
    await page.getByRole("link", { name: "مطاحن سيقا" }).click();
    await page.getByRole("link", { name: "كشف الحساب" }).click();
    await expect(page.getByTestId("statement-closing")).toContainText("360,000");
    await page.screenshot({ path: `${DIR}/statement-390.png`, fullPage: true });
    await printsDocumentOnly(page, /كشف حساب مطاحن سيقا/);
    const pdf = await page.pdf({ format: "A4", printBackground: true, path: `${DIR}/statement-phone.pdf` });
    expect(pdf.byteLength).toBeGreaterThan(1000);

    // no screen scrolls sideways at 390 px; each is kept at 390 and 1280 for review
    const screens: [string, string][] = [
      ["quick-buy", `/${w.companyId}/purchases/new`], ["invoice", `/${w.companyId}/purchases/invoices/${w.invoiceId}`], ["order", `/${w.companyId}/purchases/orders/${w.order.id}`],
      ["payables", `/${w.companyId}/purchases/payables`], ["pay", `/${w.companyId}/purchases/payments/new?supplier=${w.supplierId}`], ["reports", `/${w.companyId}/purchases/reports?group=supplier`],
    ];
    for (const [name, url] of screens) {
      for (const [size, viewport] of [["390", PHONE], ["1280", DESKTOP]] as const) {
        await page.setViewportSize(viewport);
        await page.goto(url);
        await expect(page.getByRole("heading").first()).toBeVisible();
        const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
        expect(wide, `${name} at ${size}px scrolls sideways`).toBeLessThanOrEqual(1);
        await page.screenshot({ path: `${DIR}/${name}-${size}.png`, fullPage: true });
      }
    }
  });
});
