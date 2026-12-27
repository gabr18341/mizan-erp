import { expect, test } from "@playwright/test";

// T014-5 on the sample page: one line per operation, on a phone and a desktop. What the database gives, and hides, is in supabase/tests/t14_audit; the page
// against the real database is in e2e/nav-n4b.spec.ts.
for (const width of [1280, 390]) {
  test(`each operation is one line, with its document's page, before and after, and nothing of what may not be read (${width}px)`, async ({ page }) => {
    await page.setViewportSize({ width, height: 844 });
    await page.goto("/design/settings/audit");
    const line = (n: number) => page.getByTestId(`audit-${n}`);
    await expect(page.getByTestId(/^audit-\d+$/)).toHaveCount(13);
    await expect(line(1)).toContainText("سداد بالسند PAY-MAIN-000041 للمورد مورد تجريبي");
    await expect(line(1)).toContainText("تأكيد أن ما زاد عما علينا للمورد دفعة مقدمة");
    await expect(line(1).getByRole("link", { name: "PAY-MAIN-000041" })).toHaveAttribute("href", /purchases\/payments\/r1$/);
    await expect(line(3)).toContainText(/حد الدين: 100,000 ج\.س\s*250,000 ج\.س/);
    await expect(line(4)).toContainText("بموافقة owner@example.test");
    await expect(line(5)).toContainText("رفع مستندات من نقطة البيع");
    await expect(line(5).getByRole("link")).toHaveCount(6);
    // not his to read: the sentence and the number, no link, no figure
    await expect(line(12)).toContainText("اعتماد مرتجع المبيعات RET-KH-000012");
    for (const n of [12, 13]) { await expect(line(n).getByRole("link")).toHaveCount(0); await expect(line(n)).not.toContainText("ج.س"); }
    await expect(page.getByRole("main")).not.toContainText(/[a-z]+_[a-z]+/);
    expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)).toBeLessThanOrEqual(1);
    await expect(page.getByLabel("نوع العملية").locator("option", { hasText: "فواتير المشتريات" })).toHaveCount(1);
  });
}
