import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { hydrated } from "./hydration";
import { pdfStats } from "./pdf-stats";

// Receipts (T013) on sample data (/design/receipts): a purchase into two warehouses (form, invoice), the return that asks which one, the numbered paper and its print.
const at = (screen: string) => `/design/receipts/${screen}`;
const english = (page: Page) => page.context().addCookies([{ name: "mizan_locale", value: "en", url: "http://localhost:3100" }]);
const MONEY = /60[,.]?000|1[,.]?200[,.]?000|9[,.]?500|4[,.]?200|السعر|الإجمالي|التكلفة|القيمة|Price|Total|Cost|Value/;
const SUGAR = "سكر الأمل 1 كيلو", RICE = "أرز بسمتي 5 كيلو", MILK = "لبن بودرة 400 جرام";

test("the form: each line has its warehouse, a line without its own follows the invoice's", async ({ page }) => {
  await page.goto(at("form"));
  const top = page.getByLabel("المخزن المستلم"), of = (item: string) => page.getByLabel(`مخزن ${item}`, { exact: true });
  await expect(of(RICE)).toHaveValue(/02$/);
  const main = await top.inputValue(), back = await of(RICE).inputValue();
  expect(await of(SUGAR).inputValue()).toBe(main);
  await hydrated(top);
  await top.selectOption(back);
  await expect(of(SUGAR)).toHaveValue(back); // it had none of its own
  await expect(of(RICE)).toHaveValue(back);
  await of(RICE).selectOption(main);
  await expect(of(RICE)).toHaveValue(main);
  await expect(of(SUGAR)).toHaveValue(back);
});

test("«اشتريت بضاعة» asks for no warehouse on a line", async ({ page }) => {
  await page.goto(`${at("form")}?quick=1`);
  await expect(page.getByLabel(`كمية ${SUGAR}`)).toBeVisible();
  await expect(page.getByLabel(`مخزن ${SUGAR}`, { exact: true })).toHaveCount(0);
});

test("the invoice names the warehouses and links a numbered paper for each; into one warehouse it reads as before", async ({ page }) => {
  await page.goto(at("invoice"));
  const table = page.locator("#main").getByRole("table", { name: "الأصناف" }).first();
  await expect(table.getByRole("columnheader", { name: "المخزن", exact: true })).toBeVisible();
  for (const n of ["GRN-MAIN-000094", "GRN-MAIN-000095"]) await expect(page.getByRole("link", { name: n })).toHaveAttribute("href", /inventory\/receipts\/[0-9a-f-]{36}/);
  await expect(page.getByRole("link", { name: "اطبع كل الأذون" })).toHaveAttribute("href", /inventory\/receipts\/print\?invoice=/);
  await page.goto(`${at("invoice")}?state=one`);
  await expect(page.getByRole("link", { name: "GRN-MAIN-000094" })).toBeVisible();
  await expect(table.getByRole("columnheader", { name: "المخزن", exact: true })).toHaveCount(0);
  await expect(page.getByRole("link", { name: "اطبع كل الأذون" })).toHaveCount(0);
});

test("the return asks which warehouse, and shows only what went into it", async ({ page }) => {
  await page.goto(at("return"));
  const from = page.getByRole("group", { name: "من أي مخزن ترجع؟" }), qty = (item: string) => page.getByLabel(`كمية ${item} المرتجعة`);
  await expect(from.getByRole("radio")).toHaveCount(2);
  await expect(from.getByRole("radio").first()).toBeChecked();
  await expect(qty(SUGAR)).toBeVisible();
  await expect(qty(RICE)).toHaveCount(0);
  await hydrated(from.getByRole("radio").last());
  await qty(SUGAR).fill("1");
  await from.getByRole("radio").last().check();
  await expect(qty(RICE)).toBeVisible();
  await expect(qty(MILK)).toBeVisible();
  await expect(qty(SUGAR)).toHaveCount(0);
  await expect(page.getByText("ما كتبته للمخزن الآخر لا يدخل في هذا المرتجع", { exact: false })).toBeVisible();
});

test("the paper's page: its invoice for who opens purchases, only the number for the storekeeper; cancelled, it says why", async ({ page }) => {
  await page.goto(at("note"));
  await expect(page.getByRole("heading", { level: 1 })).toContainText("GRN-MAIN-000095");
  await expect(page.getByRole("link", { name: "PUR-MAIN-000207" })).toHaveAttribute("href", /purchases\/invoices\//);
  await expect(page.getByTestId("line-MLK1")).toContainText(/LB.2708/);
  const res = await page.goto(`${at("note")}?as=store`);
  expect(await res!.text()).not.toMatch(/1,?200,?000|60,?000|9,?500/);
  await expect(page.locator("#main").getByText("PUR-MAIN-000207").first()).toBeVisible();
  await expect(page.getByRole("link", { name: /PUR-/ })).toHaveCount(0);
  await page.goto(`${at("note")}?cancelled=1`);
  await expect(page.getByText("أُلغي هذا الإذن مع فاتورته", { exact: false })).toContainText("سُجّلت مرتين");
});

for (const [screen, pages] of [["note", 1], ["papers", 2]] as const) {
  for (const lang of ["ar", "en"] as const) {
    test(`on paper, ${screen} (${lang}): a sheet for each receipt, no price`, async ({ page }) => {
      if (lang === "en") await english(page);
      await page.goto(at(screen));
      await expect(page.locator("html")).toHaveClass(/mz-print-(report|doc)/); // the print scope is on
      await page.emulateMedia({ media: "print" });
      const sheets = page.getByTestId("slip-paper");
      await expect(sheets).toHaveCount(pages);
      await expect(sheets.last()).toContainText("GRN-MAIN-000095");
      expect(await page.locator("body").innerText()).not.toMatch(MONEY);
      expect(pdfStats(await page.pdf({ preferCSSPageSize: true })).pages).toBe(pages);
    });
  }
}

for (const width of [320, 390, 1280]) {
  test(`no screen runs off a window ${width} wide`, async ({ page }) => {
    await page.setViewportSize({ width, height: 800 });
    // the papers on a screen of 320 are left out, as those of the deliveries are: a sheet keeps the columns of its goods
    for (const s of ["form", "form?quick=1", "invoice", "return", "note", ...(width > 320 ? ["papers"] : [])]) {
      await page.goto(at(s));
      await expect(page.locator("#main")).toBeVisible();
      expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth), s).toBeLessThanOrEqual(0);
    }
  });
}

test("a warehouse chosen on a line is kept when the invoice goes to it and away again, and through another branch and back; meanwhile the form says it does not hold", async ({ page }) => {
  await page.goto(at("form"));
  const top = page.getByLabel("المخزن المستلم"), of = (item: string) => page.getByLabel(`مخزن ${item}`, { exact: true });
  const main = await top.inputValue(), back = await of(RICE).inputValue();
  const words = page.getByText("غيّرت فرع الفاتورة", { exact: false });
  await hydrated(top);
  // W -> W2 -> W: W2 was the line's own choice
  await top.selectOption(back);
  await top.selectOption(main);
  await expect(of(SUGAR)).toHaveValue(main);
  await expect(of(RICE)).toHaveValue(back);
  await expect(words).toHaveCount(0);
  // through a warehouse of another branch and back
  const other = await top.locator("option").evaluateAll((os, known) => os.map((o) => (o as HTMLOptionElement).value).find((v) => v && !known.includes(v)), [main, back]);
  await top.selectOption(other!);
  await expect(words).toContainText(RICE);
  await expect(words).toContainText(MILK);
  await expect(words).not.toContainText(SUGAR);
  await top.selectOption(main);
  await expect(words).toHaveCount(0);
  await expect(of(RICE)).toHaveValue(back);
  await expect(of(SUGAR)).toHaveValue(main);
});

test("the form says a warehouse on EVERY line it sends: null for the invoice's, and for one that does not hold in this branch", async ({ page }) => {
  const sent: { lines: { warehouseId?: string | null }[] }[] = [];
  await page.route("**/design/receipts/**", async (route) => {
    const r = route.request();
    if (r.method() !== "POST") return route.continue();
    sent.push((JSON.parse(r.postData()!) as { invoice: (typeof sent)[0] }[])[0].invoice);
    return route.abort();
  });
  await page.goto(at("form"));
  const top = page.getByLabel("المخزن المستلم"), save = page.getByRole("button", { name: "احفظ كمسودة" });
  const main = await top.inputValue(), back = await page.getByLabel(`مخزن ${RICE}`, { exact: true }).inputValue();
  await hydrated(save);
  await save.click();
  await expect.poll(() => sent.length).toBe(1);
  expect(sent[0].lines.map((l) => l.warehouseId)).toEqual([null, back, back]);
  const other = await top.locator("option").evaluateAll((os, known) => os.map((o) => (o as HTMLOptionElement).value).find((v) => v && !known.includes(v)), [main, back]);
  await expect(save).toBeEnabled();
  await top.selectOption(other!);
  await save.click();
  await expect.poll(() => sent.length).toBe(2);
  expect(sent[1].lines.map((l) => l.warehouseId)).toEqual([null, null, null]);
});
