import { expect, test } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { surplusDialog } from "./surplus-dialog";

// T014-3 on the sample page, with the action's answers written by the test (the database's own are in supabase/tests/t14_overpay). The whole way against
// the real database is in e2e/purchases.spec.ts.
const refusal = (owed: number, surplus: number) => ({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "amount", code: "exceeds_owed", currency: "SDG", owed, surplus }] } });

for (const width of [1280, 390]) {
  test(`paying above the debt: asked, asked again when the debt fell, taken back, and recorded with a yes only (${width}px)`, async ({ page }) => {
    await page.setViewportSize({ width, height: 844 });
    const answers = [refusal(1000000, 8000), refusal(600000, 408000), refusal(600000, 408000), { ok: true, data: { id: "d1111111-1111-4111-8111-111111111111", number: "PAY-MAIN-000041", unallocated: 409500, currency: "SDG" }, warnings: [] }];
    const sent: Record<string, unknown>[] = [];
    await page.route("**/design/supplier-payment", async (route) => {
      if (route.request().method() !== "POST") return route.continue();
      const input = (JSON.parse(route.request().postData() ?? "[]") as Record<string, unknown>[])[0]!;
      // the list of his debts is read again after a payment: not this test's subject
      const answer = "requestId" in input ? answers[sent.push(input) - 1] : { ok: true, data: { row: null, items: [], branchScoped: false }, warnings: [] };
      return route.fulfill({ status: 200, headers: { "content-type": "text/x-component" }, body: `0:{"a":"$@1","f":"","b":"x"}\n1:${JSON.stringify(answer)}\n` });
    });
    await page.goto("/design/supplier-payment");
    const amount = page.getByLabel(/^المبلغ/);
    await amount.fill("1008000");
    const pay = page.getByRole("button", { name: "سدّد", exact: true });
    await clickHydrated(pay);
    const dialog = surplusDialog(page);
    await expect(dialog.getByTestId("surplus-question")).toHaveText("الزيادة 8,000 ج.س دفعة مقدمة؟");
    const fact = async (label: string) => (await dialog.locator("dl > div").filter({ hasText: label }).locator("dd").first().innerText()).trim();
    expect([await fact("علينا له الآن"), await fact("المبلغ والخصم"), await fact("الزيادة")]).toEqual(["1,000,000 ج.س", "1,008,000 ج.س", "8,000 ج.س"]);
    expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)).toBeLessThanOrEqual(1);
    // a colleague paid meanwhile
    await dialog.getByRole("button", { name: "نعم، دفعة مقدمة" }).click();
    await expect(dialog).toContainText("تغيّر ما علينا للمورد بعد أن أكّدت");
    await expect(dialog.getByTestId("surplus-question")).toHaveText("الزيادة 408,000 ج.س دفعة مقدمة؟");
    await dialog.getByRole("button", { name: "ارجع" }).last().click();
    await expect(dialog).toHaveCount(0);
    await expect(page.getByText("لم يُسجَّل شيء: المبلغ أكبر مما علينا للمورد بمقدار 408,000 ج.س.", { exact: false })).toBeVisible();
    await expect(amount).toHaveValue("1008000");
    expect(sent.map((s) => s.confirmSurplus)).toEqual([undefined, "8000.00"]);
    // again, with a yes
    await pay.click();
    await dialog.getByRole("button", { name: "نعم، دفعة مقدمة" }).click();
    // what the server left on his account, not the 408,000 he was asked about
    await expect(page.getByTestId("payment-done")).toHaveText("سُجّل السداد PAY-MAIN-000041، ومنه 409,500 ج.س على حساب المورد دون ربطها بفاتورة.");
    expect(sent.map((s) => s.confirmSurplus)).toEqual([undefined, "8000.00", undefined, "408000.00"]);
    expect(new Set(sent.map((s) => s.requestId)).size, "one request id").toBe(1);
  });
}
