import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

import { clickHydrated } from "./hydration";
import { expectNotice } from "./notice";

// T014-1 against a real database (CI: local stack): a count line is compared with the book at the moment it was counted.
//  - the owner's case on the screens: 98 counted of 100 (typed 98, 97, then 98 again), 21 sold, posted: -2 and 77;
//  - a sale made offline before the counting and uploaded after the post: the till is named before the post, the sale is accepted, the bell says it, and «صحّح الجرد» leads
//    to a count of that item that ends the alert.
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

async function signIn(email: string) {
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await db.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  return db;
}

type Item = { id: string; unitId: string; name: string };
type World = { companyId: string; terminalId: string; terminalCode: string; branchId: string; owner: SupabaseClient; ownerMember: string; rice: Item; sugar: Item };

/** An owner with a company, two items sold at 5,000 with 100 each in stock, and an approved terminal. */
async function world(page: Page): Promise<World> {
  const email = testEmail("count-owner");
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
  const wh = must(await owner.from("warehouses").select("id,code,branch_id").eq("company_id", companyId).eq("kind", "normal").single(), "warehouse") as { id: string; code: string; branch_id: string };
  const unit = must(await owner.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await owner.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).single(), "price list") as { id: string };
  async function item(name: string): Promise<Item> {
    const code = `IT${stamp().slice(-7)}`;
    const saved = must(await owner.rpc("item_upsert", { p_company_id: companyId, p_item: {
      code, name_ar: name, kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
      units: [{ unit_id: unit.id, factor: 1, barcodes: [] }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }],
    } }), "item_upsert") as { id: string };
    must(await owner.rpc("opening_stock_apply", { p_company_id: companyId, p_rows: [{ warehouse_code: wh.code, item_code: code, unit: "حبة", qty: "100", unit_cost: "3000" }] }), "opening");
    const iu = must(await owner.from("item_units").select("id").eq("company_id", companyId).eq("item_id", saved.id).single(), "item unit") as { id: string };
    return { id: saved.id, unitId: iu.id, name };
  }
  const rice = await item(`أرز ${stamp().slice(-4)}`);
  const sugar = await item(`سكر ${stamp().slice(-4)}`);
  const reg = must(await owner.rpc("terminal_register", { p_company_id: companyId, p_branch_id: wh.branch_id, p_name: "الكاشير 1", p_fingerprint: `fp-${stamp()}` }), "terminal_register") as { id: string };
  must(await owner.rpc("terminal_approve", { p_company_id: companyId, p_terminal_id: reg.id }), "terminal_approve");
  const term = must(await owner.from("pos_terminals").select("code").eq("id", reg.id).single(), "terminal") as { code: string };
  const me = must(await owner.from("company_members").select("id").eq("company_id", companyId).eq("role", "owner").single(), "owner member") as { id: string };
  return { companyId, terminalId: reg.id, terminalCode: term.code, branchId: wh.branch_id, owner, ownerMember: me.id, rice, sugar };
}

let seq = 0;
/** A till's sale of `qty` of the item at 5,000, made now by its clock; uploaded when the test says (pos_sync, TRD 04 §5). */
function sale(w: World, shift: string, n: number, item: Item, qty: number) {
  const total = String(5000 * qty);
  return { kind: "invoice", payload: {
    client_uuid: crypto.randomUUID(), number: `${w.terminalCode}-${String(n).padStart(6, "0")}`, shift_client_uuid: shift, cashier_member_id: w.ownerMember,
    client_created_at: new Date().toISOString(), customer_id: null, currency: "SDG",
    lines: [{ item_id: item.id, item_unit_id: item.unitId, qty: String(qty), unit_price: "5000", discount: "0", tax_id: null, tax_amount: "0", line_total: total, weight_from_barcode: false }],
    discount: "0", totals: { subtotal: total, discount_total: "0", tax_total: "0", total }, payments: [{ method: "cash", amount: total, currency: "SDG" }], change_due: "0", type: "invoice",
  } };
}
async function upload(w: World, docs: { kind: string; payload: unknown }[]) {
  const res = must(await w.owner.rpc("pos_sync", { p_company_id: w.companyId, p_terminal_id: w.terminalId, p_batch: { docs: docs.map((d) => ({ ...d, seq: ++seq })) } }), "pos_sync") as { results: { status: string }[] };
  expect(res.results.map((r) => r.status)).toEqual(docs.map(() => "posted"));
}
async function openShift(w: World): Promise<string> {
  const shift = crypto.randomUUID();
  await upload(w, [{ kind: "shift", payload: { client_uuid: shift, cashier_member_id: w.ownerMember, opened_at: new Date(Date.now() - 1000).toISOString(), opening_cash: "0" } }]);
  return shift;
}
const balance = async (w: World, item: Item) => Number((must(await w.owner.from("stock_balances").select("qty").eq("company_id", w.companyId).eq("item_id", item.id).single(), "balance") as { qty: number }).qty);

/** Starts a count of the item from the address «صحّح الجرد» uses, and waits for its sheet. */
async function startCount(page: Page, w: World, item: Item) {
  const wh = must(await w.owner.from("warehouses").select("id").eq("company_id", w.companyId).eq("kind", "normal").single(), "warehouse") as { id: string };
  await page.goto(`/${w.companyId}/inventory/counts/new?warehouse=${wh.id}&items=${item.id}`);
  await clickHydrated(page.getByRole("button", { name: "ابدأ الجرد" }));
  await expect(page.getByTestId("count-progress")).toBeVisible({ timeout: 20_000 });
}
/** Types a number in the item's line and presses Enter: the line saves itself. */
async function count(page: Page, w: World, item: Item, qty: string) {
  const box = page.getByLabel(new RegExp(`^المعدود — ${item.name}`));
  await box.fill(qty);
  await box.press("Enter");
  await expect.poll(async () => {
    const l = must(await w.owner.from("stock_count_lines").select("counted_qty,counted_at").eq("company_id", w.companyId).eq("item_id", item.id).order("counted_at", { ascending: false, nullsFirst: false }).limit(1), "line") as { counted_qty: number | null }[];
    return Number(l[0]?.counted_qty);
  }, { timeout: 20_000 }).toBe(Number(qty));
  await expect(page.getByText("حُفظ", { exact: true })).toBeVisible({ timeout: 20_000 });
}
async function sendForReview(page: Page) {
  await page.getByRole("button", { name: "أرسل للمراجعة" }).click();
  await page.getByRole("dialog").getByRole("button", { name: "أرسل للمراجعة" }).click();
  await expectNotice(page, "success", "أُرسل الجرد للمراجعة.", { timeout: 20_000 });
  // the review's buttons are there without opening the page again (T014, defect 8)
  await expect(page.getByRole("button", { name: "اعتمد الجرد" })).toBeVisible({ timeout: 20_000 });
}
async function post(page: Page, said: string) {
  await clickHydrated(page.getByRole("button", { name: "اعتمد الجرد" }));
  await page.getByRole("dialog").getByRole("button", { name: "اعتمد الجرد" }).click();
  await expectNotice(page, "success", said, { timeout: 20_000 });
  await expect(page.getByRole("button", { name: "اعتمد الجرد" })).toHaveCount(0, { timeout: 20_000 });
}

test.describe("the moment of the count, with the database", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("98 counted of 100, then 21 sold on a till, then posted: the review and the post say -2, and 77 are left", async ({ page }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const shift = await openShift(w);
    await startCount(page, w, w.rice);
    for (const q of ["98", "97", "98"]) await count(page, w, w.rice, q); // the third save is not taken for a repeat of the first
    await upload(w, [sale(w, shift, 1, w.rice, 21)]);
    await sendForReview(page);
    const row = page.getByRole("row", { name: new RegExp(w.rice.name) });
    for (const v of ["-21", "-2", "77"]) await expect(row.getByText(new RegExp(`^${v} `))).toBeVisible();
    await expect(page.getByText(/عليه وردية مفتوحة/)).toHaveCount(0); // it uploaded after the last counted line
    await post(page, "اعتُمد الجرد: تغيّر رصيد سطر واحد.");
    expect(await balance(w, w.rice)).toBe(77);
  });

  test("a sale made offline before the count and uploaded after its post: the till is named before, the sale is accepted, the bell leads to the correction, which ends it", async ({ page, browser }) => {
    test.setTimeout(300_000);
    const w = await world(page);
    const shift = await openShift(w);
    const offline = sale(w, shift, 1, w.rice, 5);
    await startCount(page, w, w.rice);
    await count(page, w, w.rice, "95");
    await sendForReview(page);
    await expect(page.getByText(new RegExp(`${w.terminalCode}\\) عليه وردية مفتوحة ولم يرفع مبيعات منذ`))).toBeVisible();
    await clickHydrated(page.getByRole("button", { name: "اعتمد الجرد" }));
    await expect(page.getByRole("dialog").getByText(/عليه وردية مفتوحة/)).toBeVisible();
    await page.getByRole("dialog").getByRole("button", { name: "اعتمد الجرد" }).click();
    await expect(page.getByText("اعتُمد الجرد: تغيّر رصيد سطر واحد.")).toBeVisible({ timeout: 20_000 });

    await upload(w, [offline]);
    expect(await balance(w, w.rice)).toBe(90); // the shelf has 95
    const fresh = await (await browser.newContext({ storageState: await page.context().storageState() })).newPage(); // a new tab: no 10-minute memory of the bell
    await fresh.goto(`/${w.companyId}`);
    const bell = fresh.getByRole("button", { name: "التنبيهات: 1", exact: true });
    await expect(bell).toBeVisible({ timeout: 20_000 });
    await clickHydrated(bell);
    await fresh.getByRole("dialog", { name: "التنبيهات" }).getByRole("link", { name: /جرد يحتاج تصحيحاً/ }).click();
    await expect(fresh).toHaveURL(/\/inventory\/counts/);
    await expect(fresh.getByText(/وصلت بعد اعتماده عملية بيع/)).toBeVisible({ timeout: 20_000 });
    await fresh.getByRole("link", { name: "صحّح الجرد" }).click();
    await expect(fresh.getByRole("button", { name: new RegExp(`^احذف .*${w.rice.name}`) })).toBeVisible({ timeout: 20_000 });
    await clickHydrated(fresh.getByRole("button", { name: "ابدأ الجرد" }));
    await expect(fresh.getByTestId("count-progress")).toBeVisible({ timeout: 20_000 });
    await count(fresh, w, w.rice, "95");
    await sendForReview(fresh);
    await post(fresh, "اعتُمد الجرد: تغيّر رصيد سطر واحد.");
    expect(await balance(w, w.rice)).toBe(95);
    await fresh.goto(`/${w.companyId}/inventory/counts`);
    await expect(fresh.getByRole("heading", { name: "الجرد", exact: true })).toBeVisible();
    await expect(fresh.getByText(/يحتاج تصحيحاً/)).toHaveCount(0);
  });
});
