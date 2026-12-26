import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { expectNotice } from "./notice";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// Quotes (عروض الأسعار) against a real database (CI: local stack, E2E_REQUIRE_SUPABASE=1; elsewhere it names why it skips), T004 follow-ups
// Task 9: a quote is written on its screen, sent on WhatsApp (a draft becomes «أُرسل») with a link that shows «عرض سعر» without a session,
// accepted, converted into the sale form's draft and posted; the quote then reads «محوّل» and links to its invoice. An expired quote is
// refused with «مدّد الصلاحية أولاً», extended in place and converted.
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

type World = { companyId: string; owner: SupabaseClient; itemCode: string; itemId: string; unitId: string; branchId: string; customer: { id: string; code: string; name: string } };

/** An owner with a company, an item sold at 5,000 with 100 in stock, and a credit customer with a Sudanese phone (as sales.spec.ts). */
async function world(page: Page): Promise<World> {
  const email = testEmail("quotes-owner");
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
  const owner = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await owner.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  const wh = must(await owner.from("warehouses").select("code,branch_id").eq("company_id", companyId).eq("kind", "normal").single(), "warehouse") as { code: string; branch_id: string };
  const unit = must(await owner.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await owner.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).single(), "price list") as { id: string };
  const itemCode = `QTE${stamp().slice(-6)}`;
  const item = must(await owner.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code: itemCode, name_ar: "أرز النيل 1 كيلو", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }],
  } }), "item_upsert") as { id: string };
  must(await owner.rpc("opening_stock_apply", { p_company_id: companyId, p_rows: [{ warehouse_code: wh.code, item_code: itemCode, unit: "حبة", qty: "100", unit_cost: "3000" }] }), "opening");
  const itemUnit = must(await owner.from("item_units").select("id").eq("company_id", companyId).eq("item_id", item.id).single(), "item unit") as { id: string };
  const upserted = must(await owner.rpc("customer_upsert", { p_company_id: companyId, p_customer: {
    name: "محمد أحمد", phone: "0912345678", currency: "SDG", credit_limit: 1000000, payment_terms_days: 30,
  } }), "customer_upsert") as { id: string };
  const customer = must(await owner.from("customers").select("id,code,name").eq("id", upserted.id).single(), "customer") as { id: string; code: string; name: string };
  return { companyId, owner, itemCode, itemId: item.id, unitId: itemUnit.id, branchId: wh.branch_id, customer };
}

/** On the sale form a converted quote opened: pay it all on credit and post; lands on the invoice. */
async function postConvertedDraft(page: Page) {
  await expect(page).toHaveURL(/\/sales\/new\?draft=[0-9a-f-]{36}$/, { timeout: 20_000 });
  await expect(page.getByTestId("sale-total")).toContainText("10,000");
  await page.getByRole("combobox", { name: "طريقة الدفع" }).selectOption("credit");
  await expect(page.getByTestId("sale-remaining")).toHaveText("المدفوع يساوي الإجمالي");
  await page.getByRole("button", { name: "اعتمد البيع" }).click();
  await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}$/, { timeout: 20_000 });
}

test.describe("sales quotes", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("create a quote, share it, accept it, convert it, post the sale: the quote reads «محوّل» and links to the invoice", async ({ page, browser }) => {
    const w = await world(page);
    await page.goto(`/${w.companyId}/sales/quotes`);
    await page.getByRole("link", { name: "عرض سعر جديد" }).first().click();
    await expect(page).toHaveURL(/\/sales\/quotes\/new$/);
    await pickOption(selectField(page, "العميل"), w.customer.code, w.customer.name);
    const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
    await expect(picker).toBeEnabled();
    await picker.fill(w.itemCode);
    await picker.press("Enter");
    const qty = page.getByLabel("الكمية أرز النيل 1 كيلو", { exact: true });
    await expect(qty).toHaveCount(1);
    await qty.fill("2");
    await expect(page.getByTestId("sale-total")).toContainText("10,000");
    await page.getByRole("button", { name: "احفظ العرض" }).click();
    await expect(page).toHaveURL(/\/sales\/quotes\/[0-9a-f-]{36}$/, { timeout: 20_000 });
    const said = await expectNotice(page, "success", "حُفظ العرض.");
    const quoteUrl = page.url().split("?")[0];
    const quoteId = quoteUrl.split("/").pop()!;
    await expect(page.getByTestId("quote-total")).toContainText("10,000");
    const saved = must(await w.owner.from("sales_quotes").select("number,status").eq("id", quoteId).single(), "quote") as { number: string; status: string };
    await expect(said.getByRole("link", { name: saved.number })).toHaveAttribute("href", new RegExp(quoteId));
    expect(saved.status).toBe("draft");

    // WhatsApp: the message carries the quote's link; a draft quote becomes «أُرسل»
    await page.context().route("https://wa.me/**", (r) => r.fulfill({ body: "whatsapp" }));
    const [popup] = await Promise.all([page.waitForEvent("popup"), page.getByRole("button", { name: "إرسال واتساب" }).click()]);
    await popup.waitForURL(/^https:\/\/wa\.me\//, { timeout: 20_000 });
    await expectNotice(page, "success", "صارت حالة العرض «أُرسل».", { timeout: 20_000 });
    const text = new URL(popup.url()).searchParams.get("text") ?? "";
    expect(text).toContain(saved.number);
    const link = text.match(/https?:\/\/\S+\/share\/[A-Za-z0-9_-]+/)?.[0];
    expect(link, text).toBeTruthy();
    await expect.poll(async () => (must(await w.owner.from("sales_quotes").select("status").eq("id", quoteId).single(), "quote") as { status: string }).status,
      { timeout: 20_000 }).toBe("sent");

    // the link without a session: «عرض سعر», its number, no payments, nothing of the app
    const anon = await browser.newContext();
    const guest = await anon.newPage();
    await guest.goto(link!);
    await expect(guest.getByRole("heading", { level: 1 })).toContainText("عرض سعر");
    await expect(guest.getByRole("heading", { level: 1 })).toContainText(saved.number);
    await expect(guest.getByText("محمد أحمد")).toBeVisible();
    await expect(guest.getByRole("heading", { name: "الدفعات" })).toHaveCount(0);
    await expect(guest.locator(`a[href*='${w.companyId}']`)).toHaveCount(0);
    await expect(guest.getByText("3,000")).toHaveCount(0); // no cost
    await anon.close();

    // accepted, then converted into the sale form's draft, then posted
    await page.goto(quoteUrl);
    await page.getByRole("button", { name: "قبله العميل" }).click();
    await expect(page.getByText("مقبول").first()).toBeVisible({ timeout: 20_000 });
    await page.getByRole("button", { name: "حوّله إلى فاتورة" }).click();
    await expect(page).toHaveURL(/\/sales\/new\?draft=[0-9a-f-]{36}$/, { timeout: 20_000 });
    // left before posting (fix round 1): the quote leads back to the draft on the sale form, not to a read-only invoice page
    await page.goto(quoteUrl);
    await expect(page.getByText("لم تُعتمد بعد (مسودة)")).toBeVisible();
    await page.getByRole("link", { name: "أكمل الفاتورة" }).click();
    await postConvertedDraft(page);
    const invoiceId = page.url().split("?")[0].split("/").pop()!;
    const inv = must(await w.owner.from("sales_invoices").select("number,status,quote_id").eq("id", invoiceId).single(), "invoice") as { number: string; status: string; quote_id: string };
    expect(inv).toMatchObject({ status: "posted", quote_id: quoteId });

    // the quote: «محوّل», and the way to its invoice
    await page.goto(quoteUrl);
    await expect(page.getByText("محوّل").first()).toBeVisible();
    await expect(page.getByText(inv.number).first()).toBeVisible();
    await page.getByRole("link", { name: "افتح الفاتورة" }).click();
    await expect(page).toHaveURL(new RegExp(`/sales/invoices/${invoiceId}$`));
    // and in the list, under «محوّل»
    await page.goto(`/${w.companyId}/sales/quotes?status=converted`);
    await expect(page.getByTestId(`quote-${saved.number}`)).toContainText("محوّل");
  });

  test("an expired quote: convert says «مدّد الصلاحية أولاً»; extended in place, it converts", async ({ page }) => {
    const w = await world(page);
    const made = must(await w.owner.rpc("sales_quote_save", { p_company_id: w.companyId, p_quote: {
      branch_id: w.branchId, customer_id: w.customer.id, quote_date: "2026-01-01", valid_until: "2026-01-02",
      lines: [{ item_id: w.itemId, item_unit_id: w.unitId, qty: 2, unit_price: 5000 }],
    } }), "sales_quote_save") as { id: string; number: string };
    await page.goto(`/${w.companyId}/sales/quotes`);
    await expect(page.getByTestId(`quote-${made.number}`)).toContainText("منتهي الصلاحية");
    await page.goto(`/${w.companyId}/sales/quotes/${made.id}`);
    await page.getByRole("button", { name: "حوّله إلى فاتورة" }).click();
    await expect(page.getByText("مدّد الصلاحية أولاً")).toBeVisible({ timeout: 20_000 });
    const until = page.getByLabel("صالح حتى (التاريخ الجديد)", { exact: true });
    await until.fill("31/12/2099");
    await until.blur();
    await page.getByRole("button", { name: "مدّد الصلاحية" }).click();
    await expect(page.getByText("مُدّدت الصلاحية")).toBeVisible({ timeout: 20_000 });
    await expect(page.getByTestId("quote-valid-until")).toContainText("2099");
    await page.getByRole("button", { name: "حوّله إلى فاتورة" }).click();
    await postConvertedDraft(page);
    const q = must(await w.owner.from("sales_quotes").select("status,valid_until").eq("id", made.id).single(), "quote") as { status: string; valid_until: string };
    expect(q).toEqual({ status: "converted", valid_until: "2099-12-31" });
  });
});
