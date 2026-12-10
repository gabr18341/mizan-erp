import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// The POS review board «مراجعة نقطة البيع» (fix wave 6) against a real database (CI: local stack, E2E_REQUIRE_SUPABASE=1; elsewhere it
// names why it skips). The till's documents are uploaded straight through pos_sync (the device protocol of TRD 04 §5), so each case
// controls exactly what the server refuses or reviews:
//  - a rejected invoice (a line's unit belongs to another item) is retried from the board after the item is corrected, and posts;
//  - a discount over the branch limit, uploaded by a cashier without approval, posts with a DISCOUNT_UNAPPROVED review: an accountant
//    (pos.sync.resolve without sales.discount.approve) is shown who may close it and has no close button; a branch manager closes it.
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
  const email = testEmail("rev-owner");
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

/** The owner invites a member of the main branch with `role`; the member signs up in a browser context of their own. */
async function invite(ownerPage: Page, browser: Browser, w: World, role: string): Promise<{ page: Page; db: SupabaseClient; memberId: string }> {
  const email = testEmail(`rev-${role}`);
  await ownerPage.goto(`/${w.companyId}/settings/members`);
  await ownerPage.getByLabel("البريد الإلكتروني").fill(email);
  await ownerPage.getByLabel("الدور").selectOption(role);
  await ownerPage.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await ownerPage.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
  const link = await ownerPage.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
  const page = await (await browser.newContext()).newPage();
  await page.goto(link);
  await page.getByRole("link", { name: "أنشئ حساباً" }).click();
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.getByRole("button", { name: "اقبل الدعوة" }).click();
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  const db = await signIn(email);
  const m = must(await w.owner.from("company_members").select("id").eq("company_id", w.companyId).eq("invited_email", email).single(), "member") as { id: string };
  return { page, db, memberId: m.id };
}

let seq = 0;
/** One device sale of `item` at 5,000 less `discount`, with the unit `unitId`, as the till uploads it (pos_sync, TRD 04 §5). */
function sale(w: World, shift: string, cashier: string, n: number, line: { itemId: string; unitId: string; discount?: number }) {
  const discount = line.discount ?? 0;
  const total = 5000 - discount;
  return {
    client_uuid: crypto.randomUUID(), number: `${w.terminalCode}-${String(n).padStart(6, "0")}`, shift_client_uuid: shift, cashier_member_id: cashier,
    client_created_at: new Date().toISOString(), customer_id: null, currency: "SDG",
    lines: [{ item_id: line.itemId, item_unit_id: line.unitId, qty: "1", unit_price: "5000", discount: String(discount), tax_id: null, tax_amount: "0",
      line_total: String(total), weight_from_barcode: false }],
    discount: "0", totals: { subtotal: "5000", discount_total: String(discount), tax_total: "0", total: String(total) },
    payments: [{ method: "cash", amount: String(total), currency: "SDG" }], change_due: "0", type: "invoice",
  };
}

async function upload(db: SupabaseClient, w: World, docs: { kind: string; payload: unknown }[]) {
  const res = must(await db.rpc("pos_sync", { p_company_id: w.companyId, p_terminal_id: w.terminalId, p_batch: { docs: docs.map((d) => ({ ...d, seq: ++seq })) } }), "pos_sync") as
    { results: { status: string; issue_id?: string; error_code?: string; number?: string }[] };
  return res.results;
}

test.describe("POS review board", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("a rejected invoice is retried after fixing the item, and posts", async ({ page }) => {
    test.setTimeout(240_000);
    const w = await world(page);
    const shift = crypto.randomUUID();
    // the line names the rice but the sugar's unit: the server refuses it and keeps it as a rejected issue
    const [opened, sold] = await upload(w.owner, w, [
      { kind: "shift", payload: { client_uuid: shift, cashier_member_id: w.ownerMember, opened_at: new Date(Date.now() - 60_000).toISOString(), opening_cash: "0" } },
      { kind: "invoice", payload: sale(w, shift, w.ownerMember, 1, { itemId: w.rice.id, unitId: w.sugar.unitId }) },
    ]);
    expect(opened.status).toBe("posted");
    expect(sold.status).toBe("rejected");

    await page.goto(`/${w.companyId}/sales`);
    // the hub card (the side menu's sub-link has the same name: stay inside the page's main region, review I-3.1)
    await page.getByRole("main").getByRole("link", { name: /مراجعة نقطة البيع/ }).click();
    await expect(page.getByRole("heading", { name: "مراجعة نقطة البيع" })).toBeVisible();
    await expect(page.getByRole("link", { name: /مرفوضة/ })).toHaveAttribute("aria-current", "page");
    // the reason is a sentence, never a raw code
    await expect(page.getByText("VALIDATION_FAILED")).toHaveCount(0);
    await page.getByTestId(`issue-${sold.issue_id}`).getByRole("link").click();
    await expect(page.getByRole("heading", { name: /فاتورة/ })).toBeVisible();
    await expect(page.getByText("ما اعترض عليه الخادم")).toBeVisible();
    // no cost anywhere on the issue: the opening cost was 3,000 (merchant format "3,000 ج.س"); the page's own hint names the word
    // «التكلفة», so the figure is what is checked (review I-3.2)
    await expect(page.getByRole("main")).not.toContainText("3,000");

    // correct the item of line 1 to the sugar (its unit is the one sent); leaving now would ask first
    await page.getByRole("button", { name: "غيّر صنف السطر 1" }).click();
    await page.getByLabel("اختر الصنف الصحيح للسطر 1").fill(w.sugar.name);
    await page.getByRole("option", { name: new RegExp(w.sugar.name) }).click();
    await expect(page.getByTestId("retry-line-1").getByText("معدَّل")).toBeVisible();
    await page.getByRole("link", { name: "الفواتير" }).first().click();
    await expect(page.getByRole("dialog", { name: "هل تغادر دون حفظ؟" })).toBeVisible();
    await page.getByRole("button", { name: "ابقَ في الصفحة" }).click();
    await expect(page.getByTestId("retry-line-1").getByText("معدَّل")).toBeVisible();

    await page.getByRole("button", { name: "أعد المحاولة" }).click();
    await expect(page.getByText(/سُجّلت الفاتورة/)).toBeVisible({ timeout: 20_000 });
    // the refreshed page links the invoice at its top and in the outcome card: either one (review I-3.3)
    await page.getByRole("link", { name: /افتح الفاتورة/ }).first().click();
    await expect(page.getByText(w.sugar.name)).toBeVisible();

    // the issue left the rejected view and shows as closed
    await page.goto(`/${w.companyId}/sales/pos-review`);
    await expect(page.getByTestId(`issue-${sold.issue_id}`)).toHaveCount(0);
    await page.goto(`/${w.companyId}/sales/pos-review?tab=done`);
    await expect(page.getByTestId(`issue-${sold.issue_id}`).getByText("أُعيد ترحيله")).toBeVisible();
  });

  test("a discount review is closed by a branch manager, not by an accountant", async ({ page, browser }) => {
    test.setTimeout(300_000);
    const w = await world(page);
    const cashier = await invite(page, browser, w, "cashier");
    const accountant = await invite(page, browser, w, "accountant");
    const manager = await invite(page, browser, w, "branch_manager");
    const shift = crypto.randomUUID();
    // half off without any approver: it posts (the sale happened) and waits for a decision
    const [, sold] = await upload(cashier.db, w, [
      { kind: "shift", payload: { client_uuid: shift, cashier_member_id: cashier.memberId, opened_at: new Date(Date.now() - 60_000).toISOString(), opening_cash: "0" } },
      { kind: "invoice", payload: sale(w, shift, cashier.memberId, 1, { itemId: w.rice.id, unitId: w.rice.unitId, discount: 2500 }) },
    ]);
    expect(sold.status).toBe("posted");
    expect(sold.issue_id).toBeTruthy();

    // the accountant sees the review, is told which right is missing and who holds it, and has no close button
    await accountant.page.goto(`/${w.companyId}/sales/pos-review?tab=review`);
    await accountant.page.getByTestId(`issue-${sold.issue_id}`).getByRole("link").click();
    await expect(accountant.page.getByText("خصم فوق الحد بلا موافقة.").first()).toBeVisible();
    await expect(accountant.page.getByText(/اعتماد هذه المراجعة يحتاج صلاحية: اعتماد الخصم/)).toBeVisible();
    await expect(accountant.page.getByRole("button", { name: "اعتمد المراجعة" })).toHaveCount(0);
    // a review is never discarded: no discard button either
    await expect(accountant.page.getByRole("button", { name: "استبعد" })).toHaveCount(0);
    // and the server agrees
    const refused = await accountant.db.rpc("sync_issue_resolve", { p_company_id: w.companyId, p_issue_id: sold.issue_id!, p_action: "accept" });
    expect(refused.error?.message).toBe("INSUFFICIENT_PERMISSION");

    // the branch manager closes it
    await manager.page.goto(`/${w.companyId}/sales/pos-review?tab=review`);
    await manager.page.getByTestId(`issue-${sold.issue_id}`).getByRole("link").click();
    await manager.page.getByRole("button", { name: "اعتمد المراجعة" }).click();
    await manager.page.getByRole("dialog").getByLabel("ملاحظة (اختيارية)").fill("وافقت هاتفياً");
    await manager.page.getByRole("dialog").getByRole("button", { name: "اعتمد المراجعة" }).click();
    await expect(manager.page.getByText("اعتُمدت المراجعة.")).toBeVisible({ timeout: 20_000 });
    await manager.page.goto(`/${w.companyId}/sales/pos-review?tab=review`);
    await expect(manager.page.getByTestId(`issue-${sold.issue_id}`)).toHaveCount(0);
    // the closed view says it was approved (never «استُبعد»)
    await manager.page.goto(`/${w.companyId}/sales/pos-review?tab=done`);
    await expect(manager.page.getByTestId(`issue-${sold.issue_id}`).getByText("اعتُمدت المراجعة")).toBeVisible();
  });
});
