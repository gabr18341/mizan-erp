import { expect, test } from "@playwright/test";
import type { Locator, Page } from "@playwright/test";
import { hydrated } from "./hydration";
import { pickOption, selectField } from "./search-select";

// T014-2 fix round 2: the form moves to the refused field when the refusal ARRIVES, whatever the line. Real screens on sample data; the server's
// answer is written here and held back (the shops' lines are slow and drop: this is the usual case, not the rare one).
type Screen = {
  path: string;
  /** the field the server refuses, as the answer names it, and as it is found on the screen */
  refused: string; at: (page: Page) => Locator;
  fill: (page: Page) => Promise<unknown>; send: (page: Page) => Promise<unknown>;
};
const main = (page: Page) => page.getByRole("main");
const press = (page: Page, name: string) => main(page).getByRole("button", { name, exact: true }).filter({ visible: true }).last().click();
const screens: Record<string, Screen> = {
  expense: { path: "expense", refused: "amount", at: (p) => p.getByLabel(/^المبلغ/), fill: (p) => p.getByLabel(/^المبلغ/).fill("5"), send: (p) => press(p, "سجّل المصروف") },
  item: { path: "inventory/item-form", refused: "name_ar", at: (p) => main(p).getByLabel("الاسم بالعربية"), fill: (p) => main(p).getByLabel("الاسم بالعربية").fill("سكر"), send: (p) => main(p).locator("button[type=submit]").last().click() },
  branches: { path: "forms/branches", refused: "name_ar", at: (p) => main(p).getByLabel("الاسم بالعربية"),
    fill: async (p) => { await main(p).getByLabel("الاسم بالعربية").fill("فرع بحري"); await main(p).getByLabel("الرمز").fill("BH"); }, send: (p) => press(p, "احفظ") },
  voucher: { path: "vouchers?form=1", refused: "amount", at: (p) => p.getByRole("dialog").getByLabel(/^المبلغ/),
    fill: async (p) => { await pickOption(selectField(p.getByRole("dialog"), "الحساب المقابل"), "5221"); await p.getByRole("dialog").getByLabel(/^المبلغ/).fill("5"); },
    send: (p) => p.getByRole("dialog").getByRole("button", { name: "رحّل السند" }).click() },
  journal: { path: "journal-balanced", refused: "description", at: (p) => main(p).getByLabel("البيان"), fill: (p) => main(p).getByLabel("البيان").fill("إيجار"), send: (p) => press(p, "رحّل القيد") },
  // asked once more in a dialog before it is sent
  "purchase return": { path: "forms/purchase-return", refused: "amount", at: (p) => main(p).getByLabel(/^المبلغ/),
    fill: async (p) => { await pickOption(selectField(main(p), "المورد"), "شركة النيل"); await main(p).getByLabel(/^المبلغ/).first().fill("5"); },
    send: async (p) => { await main(p).locator("button[type=submit]").last().click(); await p.getByRole("dialog").locator(".mz-btn--danger").click(); } },
};

/** Every action of this page is refused for `field` after `delay`. */
async function refuse(page: Page, field: string, delay: number) {
  await page.route("**/design/**", async (route) => {
    if (route.request().method() !== "POST") return route.continue();
    await new Promise((r) => setTimeout(r, delay));
    const answer = { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field, code: "required" }] } };
    await route.fulfill({ status: 200, headers: { "content-type": "text/x-component" }, body: `0:{"a":"$@1","f":"","b":"x"}\n1:${JSON.stringify(answer)}\n` }).catch(() => undefined);
  });
}

for (const [name, s] of Object.entries(screens)) for (const delay of [100, 2500, 8000]) {
  test(`${name}: refused after ${delay / 1000} s, the refused field has the focus and is in view`, async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 664 });
    await page.goto(`/design/${s.path}`);
    await hydrated(s.at(page));
    await s.fill(page);
    await refuse(page, s.refused, delay);
    await s.send(page);
    await expect(s.at(page)).toHaveAttribute("aria-invalid", "true", { timeout: delay + 5_000 });
    await expect(s.at(page)).toBeFocused();
    await expect(s.at(page)).toBeInViewport({ ratio: 1 });
  });
}

test("the person pressed elsewhere while it was on its way: the refusal still brings him to the field", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 664 });
  await page.goto("/design/expense");
  await hydrated(screens.expense!.at(page));
  await screens.expense!.fill(page);
  await refuse(page, "amount", 2500);
  await screens.expense!.send(page);
  await page.getByRole("heading", { level: 1 }).click();
  await expect(screens.expense!.at(page)).toHaveAttribute("aria-invalid", "true", { timeout: 8_000 });
  await expect(screens.expense!.at(page)).toBeFocused();
});
