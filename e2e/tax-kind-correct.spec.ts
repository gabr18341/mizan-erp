import { createClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T007 Task 4 (T7-A2), against a real database (CI: local stack, E2E_REQUIRE_SUPABASE=1; elsewhere it names why it skips).
// A 0% tax that M1 made «standard» is on a posted sales invoice. The owner opens the taxes screen, reads what the correction does and that it
// is done once, chooses «معفاة» and a reason and confirms. The tax report then counts the posted invoice as exempt, the amounts stay, and the
// screen no longer offers the correction.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};
const TAX = "معفاة قديمة 0%";
const OPEN = "صحّح النوع (معفاة / صفرية)";
const CONFIRM = "صحّح النوع نهائياً";
/** A text matched as itself inside a longer accessible name: «(» and «/» in OPEN are literal brackets, not a regex group. */
const literal = (text: string) => new RegExp(text.replace(/[.*+?^${}()|[\]\\/]/g, "\\$&"));

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};

test("the owner corrects a legacy 0% tax to exempt once; the report follows, the amounts stay", async ({ page }) => {
  test.skip(skipReason !== null, skipReason ?? "");
  const email = testEmail("tax-correct");
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  await page.getByLabel("اسم الشركة").fill("متجر الجزيرة");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  const companyId = page.url().split("/").pop()!;
  const owner = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await owner.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);

  // the legacy tax (rate 0, standard) on a posted sales invoice of a service (no stock needed)
  const tax = must(await owner.rpc("tax_upsert", { p_company_id: companyId, p_tax: { name_ar: TAX, rate: 0 } }), "tax_upsert") as { id: string };
  const wh = must(await owner.from("warehouses").select("id").eq("company_id", companyId).eq("kind", "normal").single(), "warehouse") as { id: string };
  const unit = must(await owner.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await owner.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).single(), "price list") as { id: string };
  const item = must(await owner.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code: `TKC${stamp().slice(-6)}`, name_ar: "خدمة توصيل", kind: "service", base_unit_id: unit.id, price_currency: "SDG", track_batches: false,
    // the item carries the tax: a sale line may only name its item's own tax (sales_invoice_save_draft: tax_id/not_item_tax)
    is_weighed: false, tax_id: tax.id, units: [{ unit_id: unit.id, factor: 1, barcodes: [] }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 4000 }],
  } }), "item_upsert") as { id: string };
  const iu = must(await owner.from("item_units").select("id").eq("company_id", companyId).eq("item_id", item.id).single(), "item unit") as { id: string };
  const sale = must(await owner.rpc("sales_invoice_save_draft", { p_company_id: companyId, p_invoice: {
    request_id: crypto.randomUUID(), warehouse_id: wh.id, lines: [{ item_id: item.id, item_unit_id: iu.id, qty: 1, unit_price: 4000, tax_id: tax.id }],
    payments: [{ method: "cash", amount: 4000, currency: "SDG" }],
  } }), "sale draft") as { id: string };
  must(await owner.rpc("sales_invoice_post", { p_company_id: companyId, p_invoice_id: sale.id }), "sale post");

  // the company's day, not UTC's: from 22:00 UTC the invoice is dated tomorrow by UTC and a window to UTC's today leaves it out
  const today = new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Khartoum" }).format(new Date());
  const window = { from: `${today.slice(0, 4)}-01-01`, to: today };
  type Rep = { supplies: { sales: { standard: number; exempt: number } }; totals: unknown };
  const before = must(await owner.rpc("report_tax", { p_company_id: companyId, p_filters: window }), "report before") as Rep;
  expect(Number(before.supplies.sales.standard)).toBe(4000);
  expect(Number(before.supplies.sales.exempt)).toBe(0);
  const totalBefore = must(await owner.from("sales_invoices").select("total").eq("id", sale.id).single(), "invoice total") as { total: number };

  // the screen: what it does, once, and the confirmation
  await page.goto(`/${companyId}/accounting/taxes`);
  const row = page.getByRole("row", { name: literal(TAX) });
  // the button's name is «صحّح النوع (معفاة / صفرية) <tax>» (its hidden tail names the tax); clicked once React holds the page
  await clickHydrated(row.getByRole("button", { name: literal(OPEN) }));
  const dialog = page.getByRole("dialog");
  await expect(dialog).toContainText("ولا يتغيّر أي مبلغ ولا أي قيد");
  await expect(dialog).toContainText("التصحيح مرة واحدة فقط ولا يمكن التراجع عنه");
  await expect(dialog.getByRole("button", { name: CONFIRM })).toBeDisabled();
  await dialog.getByLabel("معفاة", { exact: true }).check();
  await expect(dialog.getByRole("button", { name: CONFIRM })).toBeDisabled();
  await dialog.getByLabel("سبب التصحيح").fill("كانت تعني معفاة منذ البداية");
  await dialog.getByRole("button", { name: CONFIRM }).click();
  await expect(page.getByText("صُحّح نوع الضريبة")).toBeVisible({ timeout: 15_000 });
  await expect(page.getByRole("dialog")).toHaveCount(0);
  // the kind column (the row's name already holds «معفاة» through the tax's own name): the new kind, no longer «عادية»
  await expect(row.getByRole("cell").nth(1)).toContainText("معفاة");
  await expect(row.getByRole("cell").nth(1)).not.toContainText("عادية");
  await expect(row).toContainText("صُحّح النوع مرة واحدة");
  await expect(row.getByRole("button", { name: literal(OPEN) })).toHaveCount(0);

  // the report follows; the amounts stay; a second correction is refused
  const after = must(await owner.rpc("report_tax", { p_company_id: companyId, p_filters: window }), "report after") as Rep;
  expect(Number(after.supplies.sales.standard)).toBe(0);
  expect(Number(after.supplies.sales.exempt)).toBe(4000);
  expect(after.totals).toEqual(before.totals);
  const totalAfter = must(await owner.from("sales_invoices").select("total").eq("id", sale.id).single(), "invoice total") as { total: number };
  expect(totalAfter.total).toBe(totalBefore.total);
  const again = await owner.rpc("tax_kind_correct", { p_company_id: companyId, p_tax_id: tax.id, p_kind: "zero", p_reason: "مرة ثانية" });
  expect(again.error?.message).toBe("VALIDATION_FAILED");
  expect(again.error?.details).toContain("already_corrected");
});
