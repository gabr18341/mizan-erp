import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { pdfStats } from "./pdf-stats";

// Deliveries (T012) on sample data (/design/deliveries): the sale's delivery choice, the invoice, the delivery form, the note and its paper, «مبيعات لم تُسلَّم».
const at = (screen: string) => `/design/deliveries/${screen}`;
const english = (page: Page) => page.context().addCookies([{ name: "mizan_locale", value: "en", url: "http://localhost:3100" }]);
const MONEY = /29[,.]?000|580[,.]?000|864[,.]?500|السعر|الإجمالي|التكلفة|القيمة|Price|Total|Cost|Value/;

test("the sale: delivered later, each line from its own warehouse", async ({ page }) => {
  await page.goto(at("sale"));
  await expect(page.getByLabel("التسليم", { exact: true })).toHaveValue("later");
  await expect(page.getByText("تبقى البضاعة في المخزن محجوزة للعميل")).toBeVisible();
  await expect(page.getByLabel(/^مخزن أرز/)).toHaveValue(/02$/);
  await page.getByLabel("التسليم", { exact: true }).selectOption("immediate");
  await expect(page.getByText("تخرج البضاعة من المخزن مع الفاتورة.")).toBeVisible();
});

test("the price quote: each line from its own warehouse, or the branch's", async ({ page }) => {
  await page.goto(at("quote"));
  await expect(page.getByLabel(/^مخزن أرز/)).toHaveValue(/02$/);
  await expect(page.getByLabel(/^مخزن سكر/)).toHaveValue("");
  await page.getByLabel(/^مخزن سكر/).selectOption({ index: 2 });
  await expect(page.getByLabel(/^مخزن سكر/)).toHaveValue(/02$/);
});

test("the invoice: how far it has come, deliver, return, cancel the rest, its notes", async ({ page }) => {
  await page.goto(at("invoice"));
  await expect(page.getByTestId("invoice-delivery")).toHaveText("سُلِّمت جزئياً (12 من 75)");
  await expect(page.getByRole("link", { name: "سلِّم", exact: true })).toHaveAttribute("href", /inventory\/deliveries\/new\?invoice=/);
  await expect(page.getByRole("link", { name: "ألغِ الباقي" })).toHaveAttribute("href", /\/cancel-rest$/);
  await expect(page.getByRole("link", { name: "اطبع كل الأذون" })).toHaveAttribute("href", /inventory\/deliveries\/print\?invoice=/);
  await expect(page.getByRole("link", { name: "DN-MAIN-000018" })).toHaveAttribute("href", /inventory\/deliveries\//);
});

test("the form: what is left, the earliest batch first, more than the rest is refused before it is sent", async ({ page }) => {
  await page.goto(at("form"));
  await expect(page.getByLabel(/الكمية المسلَّمة سكر/)).toHaveValue("8");
  await expect(page.getByLabel(/الكمية المسلَّمة لبن.*LB-2611/)).toHaveValue("30");
  await expect(page.getByLabel(/الكمية المسلَّمة لبن.*LB-2702/)).toHaveValue("10");
  await page.getByLabel(/الكمية المسلَّمة سكر/).fill("9");
  await expect(page.getByText("أكثر من الباقي (8): قلّل الكمية.")).toBeVisible();
  await page.getByRole("button", { name: "سلِّم وأصدر الإذن" }).click();
  await expect(page.getByText("صحّح السطور المعلّمة أولاً.")).toBeVisible();
});

test("the storekeeper: the report with no invoice link and no price in the page", async ({ page }) => {
  const res = await page.goto(`${at("report")}?as=store`);
  expect(await res!.text()).not.toMatch(/864,?500|29,?000/);
  await expect(page.getByTestId(/^undelivered-INV/)).toHaveCount(5);
  await expect(page.getByRole("link", { name: /INV/ })).toHaveCount(0);
  await expect(page.getByRole("link", { name: "سلِّم", exact: true })).toHaveCount(5);
});

test("the note asks for a reason before it is reversed; a reversed one says why and offers nothing", async ({ page }) => {
  await page.goto(at("note"));
  await page.getByRole("button", { name: "اعكس الإذن" }).click();
  const dialog = page.getByRole("dialog");
  await expect(dialog.getByRole("button", { name: "اعكس الإذن" })).toBeDisabled();
  await dialog.getByLabel("سبب العكس").fill("خطأ");
  await expect(dialog.getByRole("button", { name: "اعكس الإذن" })).toBeEnabled();
  await page.goto(`${at("note")}?reversed=1`);
  await expect(page.getByText("خرجت كرتونة ناقصة")).toBeVisible();
  await expect(page.getByRole("button", { name: "اعكس الإذن" })).toHaveCount(0);
});

for (const [screen, pages] of [["note", 1], ["papers", 2]] as const) {
  for (const lang of ["ar", "en"] as const) {
    test(`on paper, ${screen} (${lang}): a sheet for each note, what remains, no price`, async ({ page }) => {
      if (lang === "en") await english(page);
      await page.goto(at(screen));
      await expect(page.locator("html")).toHaveClass(/mz-print-(report|doc)/); // the print scope is on
      await page.emulateMedia({ media: "print" });
      const sheets = page.getByTestId("slip-paper");
      await expect(sheets).toHaveCount(pages);
      await expect(sheets.first()).toContainText(lang === "ar" ? "الباقي" : "Remaining");
      expect(await page.locator("body").innerText()).not.toMatch(MONEY);
      expect(pdfStats(await page.pdf({ preferCSSPageSize: true })).pages).toBe(pages);
    });
  }
}

test("cancel the rest starts at all of it; its credit note says so on the page and on paper", async ({ page }) => {
  await page.goto(at("rest"));
  await expect(page.getByLabel(/الكمية الملغاة سكر/)).toHaveValue("8");
  await page.goto(at("credit"));
  await expect(page.getByRole("heading", { level: 1 })).toContainText("إلغاء ما لم يُسلَّم");
  await page.goto(at("credit-paper"));
  await expect(page.getByRole("heading", { name: /إشعار دائن: إلغاء ما لم يُسلَّم/ })).toBeVisible();
});

for (const width of [320, 390]) {
  test(`no screen runs off a phone ${width} wide`, async ({ page }) => {
    await page.setViewportSize({ width, height: 800 });
    for (const s of ["sale", "quote", "invoice", "invoices", "form", "note", "report", "rest", "return", "item"]) {
      await page.goto(at(s));
      await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
      expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth), s).toBeLessThanOrEqual(0);
    }
  });
}
