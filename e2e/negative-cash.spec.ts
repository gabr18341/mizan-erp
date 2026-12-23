import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { negativeCashDialog, recordAnyway } from "./negative-cash-dialog";
import { openOptions, pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T008-1, against the real database (CI: local stack, E2E_REQUIRE_SUPABASE=1): paying from an empty box is asked about with the balance, the amount
// and what is left; «ارجع» records nothing and leaves the draft a draft; «سجّل رغم ذلك» records it once and leaves its trace. The last
// block needs no database: the sample pages, with the action's answer written by the test.
const PASSWORD = "E2e-pass-" + Date.now();
const [LOCAL, DOMAIN] = (process.env.E2E_EMAIL ?? "e2e@mizan.test").split("@");
const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => { if (r.error) throw new Error(`${what}: ${r.error.message}`); return r.data; };

/** Each figure beside its own word. */
const factOf = (dialog: Locator) => async (label: string) => (await dialog.locator("dl > div").filter({ hasText: label }).locator("dd").first().innerText()).trim();

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });

async function owner(page: Page): Promise<{ companyId: string; db: SupabaseClient }> {
  const email = `${LOCAL}+e2e-below${Date.now()}@${DOMAIN}`;
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  await page.getByLabel("اسم الشركة").fill("بقالة الخزينة");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  const db = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await db.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  return { companyId: page.url().split("/").pop()!, db };
}

test.describe("a payment that takes a cash box below zero", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("an expense from an empty box: the figures, «ارجع» records nothing, «سجّل رغم ذلك» records it once; the next one starts from there", async ({ page }) => {
    test.setTimeout(120_000);
    const w = await owner(page);
    const vouchers = async () => must(await w.db.from("vouchers").select("status,number,amount").eq("company_id", w.companyId).order("created_at"), "vouchers") as { status: string; number: string | null; amount: number }[];
    await page.goto(`/${w.companyId}/expense`);
    await page.getByLabel(/^المبلغ/).fill("45000");
    await pickOption(selectField(page, "نوع المصروف"), "كهرباء");
    const record = page.getByRole("button", { name: "سجّل المصروف" });
    await clickHydrated(record);
    const dialog = negativeCashDialog(page);
    await expect(dialog).toBeVisible({ timeout: 20_000 });
    await expect(dialog.getByTestId("negative-cash")).toContainText("لا يكفي رصيدها لهذا المبلغ، وتصير تحت الصفر بعد تسجيله.");
    const fact = factOf(dialog);
    expect(await fact("الرصيد الآن")).toBe("0 ج.س");
    expect(await fact("المبلغ")).toBe("45,000 ج.س");
    expect(await fact("الرصيد بعده")).toBe("-45,000 ج.س");

    await dialog.getByRole("button", { name: "ارجع" }).last().click();
    await expect(dialog).toHaveCount(0);
    await expect(page.getByText("لم يُسجَّل شيء، لأن الرصيد لا يكفي.", { exact: false })).toBeVisible();
    expect(await vouchers()).toEqual([{ status: "draft", number: null, amount: 45000 }]);

    await record.click();
    await recordAnyway(page);
    await expect(page.getByText("تم تسجيل المصروف")).toBeVisible({ timeout: 20_000 });
    const [one, ...more] = await vouchers();
    expect(more, "the same draft, posted: no second one").toEqual([]);
    expect(one).toMatchObject({ status: "posted", amount: 45000 });
    const log = must(await w.db.rpc("audit_log_list", { p_company_id: w.companyId, p_filters: { action: "negative_cash_confirmed" } }), "audit") as { items: { new_data: Record<string, unknown> }[] };
    expect(log.items.map((i) => i.new_data)).toEqual([expect.objectContaining({ balance_before: 0, amount: 45000, balance_after: -45000 })]);

    // below zero already: asked again, from where it stands
    await page.getByLabel(/^المبلغ/).fill("5000");
    await pickOption(selectField(page, "نوع المصروف"), "كهرباء");
    await record.click();
    await expect(dialog).toBeVisible({ timeout: 20_000 });
    expect(await fact("الرصيد الآن")).toBe("-45,000 ج.س");
    expect(await fact("الرصيد بعده")).toBe("-50,000 ج.س");
    await recordAnyway(page);
    await expect.poll(async () => (await vouchers()).filter((v) => v.status === "posted").length, { timeout: 20_000 }).toBe(2);
  });

  test("money in the box: recorded with no question", async ({ page }) => {
    const w = await owner(page);
    must(await w.db.rpc("opening_balances_apply", { p_company_id: w.companyId, p_rows: [{ account_code: "1111", debit: 100000 }] }), "opening");
    await page.goto(`/${w.companyId}/expense`);
    await page.getByLabel(/^المبلغ/).fill("100000");
    await pickOption(selectField(page, "نوع المصروف"), "كهرباء");
    await clickHydrated(page.getByRole("button", { name: "سجّل المصروف" }));
    await expect(page.getByText("تم تسجيل المصروف")).toBeVisible({ timeout: 20_000 });
    await expect(negativeCashDialog(page)).toHaveCount(0);
  });

  // what the pound box holds, from its posted lines
  const boxHolds = async (w: { companyId: string; db: SupabaseClient }) => {
    const { rows } = must(await w.db.rpc("report_cash_movement", { p_company_id: w.companyId, p_filters: {} }), "cash report") as { rows: { currency: string; closing: number }[] };
    return Number(rows.find((x) => x.currency === "SDG")!.closing);
  };

  test("a receipt cancelled and a journal entry reversed, after their money was spent: asked over their own dialog, then recorded", async ({ page }) => {
    test.setTimeout(120_000);
    const w = await owner(page);
    const box = must(await w.db.from("cash_accounts").select("id,account_id,branch_id").eq("company_id", w.companyId).eq("currency", "SDG").eq("kind", "cash").single(), "box") as { id: string; account_id: string; branch_id: string };
    const accounts = must(await w.db.from("accounts").select("id,code").eq("company_id", w.companyId).in("code", ["4213", "5222"]), "accounts") as { id: string; code: string }[];
    const acc = (code: string) => accounts.find((a) => a.code === code)!.id;
    const voucher = async (v: object) => {
      const d = must(await w.db.rpc("voucher_save_draft", { p_company_id: w.companyId, p_voucher: { cash_account_id: box.id, ...v } }), "draft") as { id: string };
      return must(await w.db.rpc("voucher_post", { p_company_id: w.companyId, p_voucher_id: d.id }), "post") as { number: string };
    };
    const receipt = await voucher({ type: "receipt", counter_account_id: acc("4213"), amount: 60 });
    const draft = must(await w.db.rpc("journal_save_draft", { p_company_id: w.companyId, p_entry: { branch_id: box.branch_id, entry_date: new Intl.DateTimeFormat("en-CA", { timeZone: "Africa/Khartoum" }).format(),
      lines: [{ account_id: box.account_id, debit: 40 }, { account_id: acc("4213"), credit: 40 }] } }), "entry draft") as { id: string };
    must(await w.db.rpc("journal_post", { p_company_id: w.companyId, p_entry_id: draft.id }), "entry");
    await voucher({ type: "expense", category_account_id: acc("5222"), amount: 100 });
    expect(await boxHolds(w)).toBe(0);

    await page.goto(`/${w.companyId}/accounting/vouchers`);
    await clickHydrated(page.getByRole("row").filter({ hasText: receipt.number }).getByRole("button", { name: /^ألغِ السند/ }));
    const cancel = page.getByRole("dialog", { name: `ألغِ السند ${receipt.number}` });
    await cancel.getByLabel("سبب الإلغاء").fill("سُجّل بالخطأ");
    await cancel.getByRole("button", { name: "ألغِ السند", exact: true }).click();
    await expect(negativeCashDialog(page)).toBeVisible({ timeout: 20_000 });
    await page.keyboard.press("Escape");
    await expect(negativeCashDialog(page)).toHaveCount(0);
    await expect(cancel.getByLabel("سبب الإلغاء"), "his reason stays").toHaveValue("سُجّل بالخطأ");
    expect(await boxHolds(w)).toBe(0);
    await cancel.getByRole("button", { name: "ألغِ السند", exact: true }).click();
    await recordAnyway(page);
    await expect(cancel).toHaveCount(0, { timeout: 20_000 });
    expect(await boxHolds(w)).toBe(-60);

    await page.goto(`/${w.companyId}/accounting/journals/${draft.id}`);
    await clickHydrated(page.getByRole("button", { name: "اعكس القيد" }));
    const reverse = page.getByRole("dialog", { name: "اعكس القيد" });
    await reverse.getByLabel("سبب العكس").fill("قيد بالخطأ");
    await reverse.getByRole("button", { name: "اعكس القيد" }).click();
    await recordAnyway(page);
    await expect(reverse).toHaveCount(0, { timeout: 20_000 });
    expect(await boxHolds(w)).toBe(-100);
  });

  test("a sale paid in dollars gives pounds back out of an empty box, and its return refunds in cash: each asked, each recorded once", async ({ page }) => {
    test.setTimeout(120_000);
    const w = await owner(page);
    const one = async <T,>(table: string, columns: string, where: Record<string, unknown>) => must(await w.db.from(table).select(columns).eq("company_id", w.companyId).match(where).limit(1).single(), table) as T;
    const branch = await one<{ id: string }>("branches", "id", {});
    const wh = await one<{ code: string }>("warehouses", "code", { kind: "normal" });
    const unit = await one<{ id: string }>("units", "id", { name_ar: "حبة" });
    const list = await one<{ id: string }>("price_lists", "id", { is_default: true });
    const code = `RIC${String(Date.now()).slice(-6)}`;
    must(await w.db.rpc("item_upsert", { p_company_id: w.companyId, p_item: { code, name_ar: "أرز النيل", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
      units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }] } }), "item");
    must(await w.db.rpc("opening_stock_apply", { p_company_id: w.companyId, p_rows: [{ warehouse_code: wh.code, item_code: code, unit: "حبة", qty: "10", unit_cost: "3000" }] }), "stock");
    must(await w.db.rpc("exchange_rate_set", { p_company_id: w.companyId, p_currency: "USD", p_rate: 2500 }), "rate");
    must(await w.db.rpc("cash_account_upsert", { p_company_id: w.companyId, p_cash_account: { kind: "cash", currency: "USD", branch_id: branch.id, name: "خزينة الدولار" } }), "dollar box");

    // 5,000 paid with 3 dollars at 2,500: 2,500 pounds back
    await page.goto(`/${w.companyId}/sales/new`);
    const picker = page.getByRole("combobox", { name: "أضف صنفاً (الاسم أو الكود أو الباركود)" });
    await expect(picker).toBeEnabled();
    await picker.fill(code);
    await picker.press("Enter");
    await expect(page.getByTestId("sale-total")).toContainText("5,000");
    await page.getByRole("combobox", { name: "طريقة الدفع" }).selectOption("cash_usd");
    await page.getByLabel("المبلغ (USD)").fill("3");
    await expect(page.getByTestId("sale-change")).toContainText("2,500");
    await page.getByRole("button", { name: "اعتمد البيع" }).click();
    await recordAnyway(page);
    await expect(page).toHaveURL(/\/sales\/invoices\/[0-9a-f-]{36}\?saved=1/, { timeout: 20_000 });
    expect(await boxHolds(w)).toBe(-2500);
    const invoice = new URL(page.url()).pathname.split("/").pop()!;

    await page.goto(`/${w.companyId}/sales/invoices/${invoice}/return`);
    await page.getByLabel("الكمية المرتجعة أرز النيل").fill("1");
    await page.getByLabel("طريقة رد المبلغ").selectOption("cash");
    await clickHydrated(page.getByRole("button", { name: "سجّل المرتجع" }));
    await recordAnyway(page);
    await expect(page).toHaveURL(/\/sales\/returns\/[0-9a-f-]{36}\?saved=1/, { timeout: 20_000 });
    expect(await boxHolds(w)).toBe(-7500);
    expect(must(await w.db.from("sales_invoices").select("status").eq("company_id", w.companyId), "sales")).toEqual([{ status: "posted" }]);
    expect(must(await w.db.from("sales_returns").select("status").eq("company_id", w.companyId), "returns")).toHaveLength(1);
  });
});

// The question itself, on the sample page. The answers are the ones cash_checked_post gives (supabase/tests/cash_negative).
test.describe("the question before a box goes below zero", () => {
  const BOX = "11111111-1111-4111-8111-111111111111";
  const below = (after: number) => ({ field: "cash_account_id", code: "balance_negative", cash_account_id: BOX, name: "الخزينة الرئيسية", kind: "cash", currency: "SDG", balance_before: after + 45000, amount: 45000, balance_after: after });
  // a bank account whose balance this member may not see: named, with no figure
  const bank = { field: "cash_account_id", code: "balance_negative", cash_account_id: "33333333-3333-4333-8333-333333333333", name: "بنك الخرطوم", kind: "bank", currency: "USD" };
  const refusal = (...errors: object[]) => ({ ok: false, code: "VALIDATION_FAILED", detail: { errors, draftId: "22222222-2222-4222-8222-222222222222", version: "v1" } });

  for (const width of [1280, 390]) {
    test(`asked, asked again when the balance fell, taken back, and sent only with a yes (${width}px)`, async ({ page }) => {
      await page.setViewportSize({ width, height: 844 });
      const answers = [refusal(below(-20000)), refusal(below(-32500.5), bank), { ok: true, data: { number: "EXP-1" }, warnings: [] }];
      const sent: Record<string, unknown>[] = [];
      await page.route("**/design/expense", async (route) => {
        if (route.request().method() !== "POST") return route.continue();
        sent.push((JSON.parse(route.request().postData() ?? "[]") as Record<string, unknown>[])[0]!);
        return route.fulfill({ status: 200, headers: { "content-type": "text/x-component" }, body: `0:{"a":"$@1","f":"","b":"x"}\n1:${JSON.stringify(answers[sent.length - 1])}\n` });
      });
      await page.goto("/design/expense");
      await page.getByLabel(/^المبلغ/).fill("45000");
      const record = page.getByRole("button", { name: "سجّل المصروف" });
      await clickHydrated(record);
      const dialog = negativeCashDialog(page);
      await expect(dialog).toContainText("الخزينة «الخزينة الرئيسية» لا يكفي رصيدها لهذا المبلغ، وتصير تحت الصفر بعد تسجيله.");
      const fact = factOf(dialog);
      expect([await fact("الرصيد الآن"), await fact("المبلغ"), await fact("الرصيد بعده")]).toEqual(["25,000 ج.س", "45,000 ج.س", "-20,000 ج.س"]);
      expect(sent[0]).not.toHaveProperty("cashConfirm");

      await dialog.getByRole("button", { name: "سجّل رغم ذلك" }).click();
      await expect(dialog).toContainText("تغيّر الرصيد بعد أن أكّدت، فراجع الأرقام الجديدة.");
      await expect(dialog).toContainText("الحساب «بنك الخرطوم» لا يكفي رصيده لهذا المبلغ، ويصير تحت الصفر بعد تسجيله.");
      await expect(dialog.locator("dl"), "the bank account has no figure").toHaveCount(1);
      expect(sent[1], "the same draft and the same press, with a yes to the figure shown").toMatchObject({ id: "22222222-2222-4222-8222-222222222222", version: "v1", requestId: sent[0]!.requestId, cashConfirm: [{ cashAccountId: BOX, balanceAfter: -20000 }] });
      expect(await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth), "no sideways scroll").toBeLessThanOrEqual(0);

      await dialog.getByRole("button", { name: "ارجع" }).last().click();
      await expect(dialog).toHaveCount(0);
      await expect(page.getByText("لم يُسجَّل شيء، لأن الرصيد لا يكفي.", { exact: false })).toBeVisible();
      expect(sent, "going back sends nothing").toHaveLength(2);

      await record.click();
      await expect(page.getByText("تم تسجيل المصروف")).toBeVisible();
      expect(sent[2], "a new press carries no old yes").not.toHaveProperty("cashConfirm");
    });
  }

  // Escape, and Android's back, close the question alone: the voucher under it keeps what was typed, and says that nothing was recorded
  test("Escape over a new voucher and over a voucher's cancel", async ({ page }) => {
    const sent: Record<string, unknown>[] = [];
    await page.route("**/design/vouchers", async (route) => {
      if (route.request().method() !== "POST") return route.continue();
      sent.push((JSON.parse(route.request().postData() ?? "[]") as Record<string, unknown>[])[0]!);
      return route.fulfill({ status: 200, headers: { "content-type": "text/x-component" }, body: `0:{"a":"$@1","f":"","b":"x"}\n1:${JSON.stringify(refusal(below(-20000)))}\n` });
    });
    const nothing = "لم يُسجَّل شيء، لأن الرصيد لا يكفي.";
    const question = negativeCashDialog(page);
    await page.goto("/design/vouchers");
    await clickHydrated(page.getByRole("button", { name: "سند جديد" }));
    const voucher = page.getByRole("dialog", { name: "سند جديد" });
    await voucher.getByLabel("سند صرف").check();
    const counter = selectField(voucher, "الحساب المقابل", false);
    await (await openOptions(counter)).getByRole("option").first().click();
    const account = await counter.inputValue();
    await voucher.getByLabel(/^المبلغ/).fill("45000");
    await voucher.getByLabel(/^المرجع/).fill("REF-7");
    await voucher.getByRole("button", { name: "رحّل السند" }).click();
    await expect(question).toBeVisible();
    await page.keyboard.press("Escape");
    await expect(question).toHaveCount(0);
    await expect(voucher, "the voucher is still open").toBeVisible();
    await expect(voucher.getByText(nothing, { exact: false })).toBeVisible();
    await expect(voucher.getByLabel(/^المبلغ/)).toHaveValue("45000");
    await expect(voucher.getByLabel(/^المرجع/)).toHaveValue("REF-7");
    await expect(counter).toHaveValue(account);
    expect(sent).toHaveLength(1);
    // the next Escape is the voucher's own
    await page.keyboard.press("Escape");
    await expect(voucher).toHaveCount(0);

    await page.getByRole("row").filter({ hasText: "RCV-MAIN-000031" }).getByRole("button", { name: /^ألغِ السند/ }).click();
    const cancel = page.getByRole("dialog", { name: "ألغِ السند RCV-MAIN-000031" });
    await cancel.getByLabel("سبب الإلغاء").fill("سُجّل بالخطأ");
    await cancel.getByRole("button", { name: "ألغِ السند", exact: true }).click();
    await expect(question).toBeVisible();
    await page.keyboard.press("Escape");
    await expect(question).toHaveCount(0);
    await expect(cancel.getByText(nothing, { exact: false })).toBeVisible();
    await expect(cancel.getByLabel("سبب الإلغاء")).toHaveValue("سُجّل بالخطأ");
    expect(sent).toHaveLength(2);
  });
});
