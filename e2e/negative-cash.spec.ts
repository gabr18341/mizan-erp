import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { negativeCashDialog, recordAnyway } from "./negative-cash-dialog";
import { pickOption, selectField } from "./search-select";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// T008-1, against the real database (CI: local stack, E2E_REQUIRE_SUPABASE=1): paying from an empty box is asked about with the balance, the amount
// and what is left; «ارجع» records nothing and leaves the draft a draft; «سجّل رغم ذلك» records it once and leaves its trace. The last
// two need no database: /design/expense, with the action's answer written by the test.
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
});
