import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { pdfStats } from "./pdf-stats";

// The stock slips (الأذون المخزنية, T011) on sample data (/design/inventory/slips): the list, a slip, a POS shift, a document's section and the sheet.
// With the database: vouchers-db.spec.ts (a real voucher's slip, its paper, the list, the item card, and no cost for a storekeeper).
const at = (screen: string) => `/design/inventory/slips/${screen}`;
const english = (page: Page) => page.context().addCookies([{ name: "mizan_locale", value: "en", url: "http://localhost:3100" }]);
const MONEY = /611[,.]?900|433[,.]?400|123[,.]?000|418[,.]?350|القيمة|التكلفة|السعر|الإجمالي|Value|Cost|Price|Total/;

test("the list: every source with its filters, the document's link, the slip's button and the two ways to create", async ({ page }) => {
  await page.goto(at("list"));
  await expect(page.getByRole("heading", { level: 1, name: "الأذون المخزنية" })).toBeVisible();
  await expect(page.getByTestId(/^slip-/)).toHaveCount(16);
  await expect(page.getByRole("link", { name: "INV‑MAIN‑000150" })).toHaveAttribute("href", /\/sales\/invoices\//);
  await expect(page.getByRole("columnheader", { name: "القيمة" })).toBeVisible();
  for (const label of ["المصدر", "رقم المستند", "النوع", "رمز الصنف", "من", "إلى"]) await expect(page.getByLabel(label, { exact: true }).first()).toBeVisible();
  await expect(page.getByRole("link", { name: "إذن إضافة", exact: true })).toHaveAttribute("href", /receipt-vouchers\/new/);
  await expect(page.getByRole("link", { name: "إذن صرف", exact: true })).toHaveAttribute("href", /issue-vouchers\/new/);
});

test("a storekeeper without the cost: no value anywhere in the page, and a document he may not open is a number", async ({ page }) => {
  const res = await page.goto(`${at("list")}?as=store`);
  expect(await res!.text()).not.toMatch(/354,?000|18,000|"value":"/);
  await expect(page.getByRole("columnheader", { name: "القيمة" })).toHaveCount(0);
  await expect(page.getByRole("link", { name: "TRF‑MAIN‑000014" })).toBeVisible();
  await page.goto(`${at("slip")}?as=store`);
  await expect(page.getByText("INV‑MAIN‑000150").first()).toBeVisible();
  await expect(page.getByRole("link", { name: "INV‑MAIN‑000150" })).toHaveCount(0);
});

test("empty: it says so and offers the two slips", async ({ page }) => {
  await page.goto(at("empty"));
  await expect(page.getByText("لا حركات في هذه الفترة.")).toBeVisible();
  await expect(page.getByRole("link", { name: "إذن إضافة", exact: true })).toHaveCount(2);
});

test("a shift opens to its sales", async ({ page }) => {
  await page.goto(at("shift"));
  await expect(page.getByRole("heading", { name: "عمليات الوردية (4)" })).toBeVisible();
  await expect(page.getByTestId(/^sale-/)).toHaveCount(4);
});

for (const [screen, name] of [["slip", "a slip's page"], ["print", "the print page"], ["shift", "a shift"]] as const) {
  for (const lang of ["ar", "en"] as const) {
    test(`on paper, ${name} (${lang}): one sheet, two signature boxes, no price, cost or total`, async ({ page }) => {
      if (lang === "en") await english(page);
      await page.goto(at(screen));
      await page.emulateMedia({ media: "print" });
      const sheet = page.getByTestId("slip-paper");
      await expect(sheet).toBeVisible();
      await expect(sheet.locator(".mz-pd__sign-box")).toHaveCount(2);
      // everything the printer gets, the shell and the screen included
      expect(await page.locator("body").innerText()).not.toMatch(MONEY);
      expect(pdfStats(await page.pdf({ preferCSSPageSize: true })).pages).toBe(1);
    });
  }
}

test("a document's section: a line for each warehouse, each with its slip and its paper; not on the document's own paper", async ({ page }) => {
  await page.goto(at("document"));
  const lines = page.getByRole("listitem").filter({ has: page.getByRole("link", { name: "اطبع" }) });
  await expect(lines).toHaveCount(2);
  await expect(lines.first().getByRole("link", { name: "اطبع" })).toHaveAttribute("href", /\/inventory\/slips\/stock_transfer\..+\.in\/print/);
  await page.emulateMedia({ media: "print" });
  await expect(lines.first()).toBeHidden();
});

for (const lang of ["ar", "en"] as const) {
  test(`the slip of a cancelled invoice (${lang}): void across the sheet`, async ({ page }) => {
    if (lang === "en") await english(page);
    await page.goto(`${at("print")}?cancelled=1`);
    await page.emulateMedia({ media: "print" });
    await expect(page.locator(".mz-pd__mark")).toBeVisible();
    await expect(page.locator(".mz-pd__mark")).toHaveText(lang === "en" ? "Cancelled" : "ملغى");
    await page.goto(at("print"));
    await expect(page.locator(".mz-pd__mark")).toHaveCount(0);
  });
}

test("every control of the list that a person or a screen reader can reach has a name", async ({ page }) => {
  await page.goto(at("list"));
  await expect(page.getByTestId(/^slip-/).first()).toBeVisible();
  // what is hidden from assistive technology (the arrow drawn beside a named combobox, the native picker under a named calendar button) is no control
  const unnamed = await page.locator("main").evaluate((main) => [...main.querySelectorAll<HTMLElement>("button, input:not([type=hidden]), select, a")]
    .filter((e) => !e.closest("[aria-hidden=true]") && !(e as HTMLInputElement).labels?.length && !e.getAttribute("aria-label") && !e.getAttribute("aria-labelledby") && !e.textContent?.trim())
    .map((e) => e.outerHTML.slice(0, 160)));
  expect(unnamed).toEqual([]);
  // and what is hidden cannot be reached with the keyboard either
  expect(await page.locator("main [aria-hidden=true]:is(button, input)").evaluateAll((els) => els.filter((e) => (e as HTMLElement).tabIndex !== -1).length)).toBe(0);
});

test("on a phone nothing scrolls sideways", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  for (const lang of ["ar", "en"]) {
    if (lang === "en") await english(page);
    for (const s of ["list", "empty", "slip", "shift", "document", "print"]) {
      await page.goto(at(s));
      await expect(page.locator("main")).toBeVisible();
      expect(await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth), `${lang} ${s}`).toBeLessThanOrEqual(0);
    }
  }
});
