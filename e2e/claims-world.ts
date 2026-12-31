import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";
import { SUPABASE_URL, joinByInvite } from "./support";

// A company with a purchase received later, for the tests of claims (T013 PR 3). The prices are figures that appear nowhere else, so a page can be searched for them.
export const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const [LOCAL, DOMAIN] = (process.env.E2E_EMAIL ?? "e2e@mizan.test").split("@");
export const testEmail = (tag: string) => `${LOCAL}+e2e-${tag}${stamp()}@${DOMAIN}`;
export const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => { if (r.error) throw new Error(`${what}: ${r.error.message}`); return r.data; };
export const RICE = 3719, DRUG = 8263;

export type ClaimWorld = { email: string; id: string; db: SupabaseClient; warehouse: string; unit: string; rice: string; drug: string; supplier: string; invoice: string; number: string; lines: string[] };
/** An owner; 10 of rice and 10 of a medicine kept by batches bought at once; nothing received. */
export async function claimWorld(page: Page, /** a tax on the rice, in per cent */ taxRate = 0): Promise<ClaimWorld> {
  const email = testEmail("claim-owner");
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  await page.getByLabel("اسم الشركة").fill("مخازن النيل");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  const id = page.url().split("/").pop()!;
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await db.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  const wh = must(await db.from("warehouses").select("id").eq("company_id", id).eq("kind", "normal").single(), "warehouse") as { id: string };
  const unit = must(await db.from("units").select("id").eq("company_id", id).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await db.from("price_lists").select("id").eq("company_id", id).eq("is_default", true).single(), "price list") as { id: string };
  const item = async (name: string, tracked: boolean) => (must(await db.rpc("item_upsert", { p_company_id: id, p_item: { code: `CLM${stamp().slice(-7)}`, name_ar: name, kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: tracked, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 15000 }] } }), `item ${name}`) as { id: string }).id;
  const rice = await item("أرز النيل", false), drug = await item("بنادول", true);
  const supplier = (must(await db.rpc("supplier_upsert", { p_company_id: id, p_supplier: { name: "شركة الحبوب", currency: "SDG", phone: "0912345678" } }), "supplier") as { id: string }).id;
  const tax = taxRate ? (must(await db.rpc("tax_upsert", { p_company_id: id, p_tax: { name_ar: "ضريبة المشتريات", rate: taxRate, is_inclusive: false } }), "tax") as { id: string }).id : null;
  const line = (item_id: string, unit_cost: number, tax_id: string | null = null) => ({ item_id, unit_id: unit.id, qty: 10, unit_cost, warehouse_id: null, ...(tax_id ? { tax_id } : {}) });
  const draft = must(await db.rpc("purchase_invoice_save_draft", { p_company_id: id, p_invoice: { request_id: crypto.randomUUID(), warehouse_id: wh.id, supplier_id: supplier, receipt_mode: "later", lines: [line(rice, RICE, tax), line(drug, DRUG)] } }), "draft") as { id: string };
  const posted = must(await db.rpc("purchase_invoice_post", { p_company_id: id, p_invoice_id: draft.id, p_request_id: crypto.randomUUID() }), "post") as { number: string };
  const lines = must(await db.from("purchase_invoice_lines").select("id").eq("invoice_id", draft.id).order("line_no"), "lines") as { id: string }[];
  return { email, id, db, warehouse: wh.id, unit: unit.id, rice, drug, supplier, invoice: draft.id, number: posted.number, lines: lines.map((l) => l.id) };
}

/** 6 of the rice arrive, and 7 of the medicine in two batches: 4 of A, 3 of B. */
export async function receiveSome(w: ClaimWorld): Promise<string> {
  const note = must(await w.db.rpc("receipt_note_post", { p_company_id: w.id, p_note: { request_id: crypto.randomUUID(), invoice_id: w.invoice, warehouse_id: w.warehouse, lines: [
    { invoice_line_id: w.lines[0], qty: 6 }, { invoice_line_id: w.lines[1], qty: 4, batch_no: "A-1", expiry_date: "2099-01-31" }, { invoice_line_id: w.lines[1], qty: 3, batch_no: "B-2", expiry_date: "2099-06-30" }] } }), "note") as { id: string };
  return note.id;
}
/** What was claimed, as the database holds it. */
export const claimsOf = async (w: ClaimWorld) => must(await w.db.from("purchase_claims").select("id,number,status,goods_amount,open_amount").eq("company_id", w.id).order("created_at"), "claims") as { id: string; number: string; status: string; goods_amount: number; open_amount: number }[];

/** A storekeeper of the branch, signed in, on a phone. */
export async function storekeeper(page: Page, browser: Browser, w: ClaimWorld): Promise<{ keeper: Page; email: string }> {
  const email = testEmail("claim-store");
  await page.goto(`/${w.id}/settings/members`);
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("الدور").selectOption("storekeeper");
  await page.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await page.getByRole("button", { name: "أرسل الدعوة" }).click();
  const keeper = await (await browser.newContext({ viewport: { width: 390, height: 844 } })).newPage();
  await joinByInvite(keeper, await page.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue(), PASSWORD);
  await expect(keeper.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  return { keeper, email };
}
