import { devices, expect, test } from "@playwright/test";
import { mkdirSync } from "node:fs";
import { clickHydrated } from "./hydration";

const DIR = process.env.INVENTORY_SHOTS_DIR ?? "test-results/screens-components";

test.describe("shared components gallery (design preview)", () => {
  test("a permission-hidden column is absent from the DOM, and the dialogs open and close", async ({ page }) => {
    await page.goto("/design/components");
    await expect(page.getByRole("heading", { name: "المكونات المشتركة" })).toBeVisible();
    const table = page.getByRole("table");
    await expect(table.getByRole("columnheader", { name: "متوسط التكلفة" })).toBeVisible();
    await page.getByLabel("أظهر عمود التكلفة (صلاحية)").uncheck();
    await expect(table.getByRole("columnheader", { name: "متوسط التكلفة" })).toHaveCount(0);
    await expect(page.locator("table").getByText("1,180.5")).toHaveCount(0);

    await page.getByRole("button", { name: "موافقة المدير" }).click();
    const dlg = page.getByRole("dialog");
    await expect(dlg.getByLabel("الرمز السري")).toHaveAttribute("type", "password");
    await dlg.getByRole("button", { name: "إلغاء" }).last().click();
    await expect(dlg).toHaveCount(0);
  });

  test("LiveStatus: an empty status line stays in the page and takes no room; a message put into it shows (M4-3)", async ({ page }) => {
    await page.goto("/design/components");
    await expect(page.getByRole("heading", { name: "سطر الحالة (LiveStatus)" })).toBeVisible();
    const status = page.getByTestId("gallery-live-status").getByRole("status");
    await expect(status).toHaveCount(1);
    await expect(status).toHaveText("");
    await page.getByRole("button", { name: "اعرض رسالة الحفظ" }).click();
    await expect(status).toHaveText("حُفظت المسودة ADJ-MAIN-12.");
  });

  test("item picker inside a form: arrows and Enter pick, and a scanner's Enter resolves the typed code WITHOUT submitting the form", async ({ page }) => {
    await page.goto("/design/components");
    const picker = page.getByRole("combobox", { name: "الصنف" });
    await expect(page.getByTestId("picker-submits")).toHaveText("مرات إرسال النموذج: 0");
    await picker.fill("سك");
    await expect(page.getByRole("listbox").getByRole("option")).toHaveCount(2);
    await picker.press("ArrowDown");
    await picker.press("Enter");
    await expect(page.getByText("الصنف المختار: سكر الأمل 1 كيلو")).toBeVisible();
    await picker.fill("RICE5");
    await picker.press("Enter"); // nothing highlighted: the typed code goes to onEnter
    await expect(page.getByText("الصنف المختار: RICE5")).toBeVisible();
    await expect(page).toHaveURL(/\/design\/components$/);
    await expect(page.getByTestId("picker-submits")).toHaveText("مرات إرسال النموذج: 0"); // the picker is inside a Form that counts submits
    // the control: a real submit of that form is counted, so the zero above is a real check
    await picker.evaluate((el) => (el.closest("form") as HTMLFormElement).requestSubmit());
    await expect(page.getByTestId("picker-submits")).toHaveText("مرات إرسال النموذج: 1");
  });

  test("a dialog with a request in flight cannot be closed by repeated Escape (Chromium closes a modal on the third one)", async ({ page }) => {
    await page.goto("/design/components");
    await clickHydrated(page.getByRole("button", { name: "نافذة قيد الحفظ" }));
    const dlg = page.getByRole("dialog");
    await expect(dlg).toBeVisible();
    for (let i = 0; i < 4; i++) await page.keyboard.press("Escape");
    await expect(dlg).toBeVisible();
    await expect(dlg.getByRole("heading", { name: "حفظ قيد التنفيذ" })).toBeVisible();
    await expect(dlg.getByRole("button", { name: "إلغاء" }).first()).toBeDisabled();
  });

  test("a dialog that is not busy still closes with Escape", async ({ page }) => {
    await page.goto("/design/components");
    await clickHydrated(page.getByRole("button", { name: "نافذة نموذج" }));
    const dlg = page.getByRole("dialog");
    await expect(dlg).toBeVisible();
    await page.keyboard.press("Escape");
    await expect(dlg).toHaveCount(0);
  });

  test("dates show day/month/year whatever the browser locale, and a typed date is kept as ISO", async ({ browser }) => {
    const ctx = await browser.newContext({ locale: "en-US" });
    const page = await ctx.newPage();
    await page.goto("/design/components");
    await expect(page.getByLabel("من تاريخ", { exact: true })).toHaveValue("01/12/2026");
    await expect(page.getByLabel("إلى تاريخ", { exact: true })).toHaveValue("31/12/2026"); // not 12/31/2026
    await page.getByLabel("من تاريخ", { exact: true }).fill("٢٥/١٢/٢٠٢٦");
    await expect(page.getByLabel("من تاريخ", { exact: true })).toHaveValue("25/12/2026");
    await expect(page.getByText("تاريخ البداية بعد تاريخ النهاية")).toHaveCount(0);
    await page.getByLabel("من تاريخ", { exact: true }).fill("31/02/2026");
    await page.getByLabel("من تاريخ", { exact: true }).blur();
    await expect(page.getByText("هذا التاريخ غير موجود")).toBeVisible();
    await ctx.close();
  });

  test("the document date defaults to today in the company's time zone", async ({ page }) => {
    await page.clock.install({ time: new Date("2026-12-03T22:30:00Z") }); // 00:30 on the 4th in Khartoum, still the 3rd in UTC
    await page.goto("/design/components");
    await expect(page.getByLabel("تاريخ المستند", { exact: true })).toHaveValue("04/12/2026");
  });

  test("quantity: a comma is refused with a field error and the unit decides the decimals", async ({ page }) => {
    await page.goto("/design/components");
    const qty = page.getByLabel("الكمية", { exact: true }).last();
    await qty.fill("1,500");
    await expect(page.getByText("بلا فاصلة")).toBeVisible();
    await qty.fill("٢٫٥");
    await expect(page.getByText("لا تقبل الكسور")).toBeVisible(); // pieces take whole numbers
    await page.getByLabel("الوحدة", { exact: true }).selectOption("k");
    await expect(page.getByText("لا تقبل الكسور")).toHaveCount(0);
    await qty.fill("1.2345");
    await expect(page.getByText("الحد الأقصى 3 خانات")).toBeVisible();
    // R41a: a loose Arabic thousands separator, two decimal points and an exponent are refused, never reshaped
    await qty.fill("٢٬٥");
    await expect(qty).toHaveValue("2٬5");
    await expect(page.getByText("فاصل الآلاف «٬» يأتي كل ثلاث خانات")).toBeVisible();
    await qty.fill("١٬٥٠٠");
    await expect(page.getByText("فاصل الآلاف")).toHaveCount(0);
    for (const bad of ["1.5.2", "1e3", "-3"]) {
      await qty.fill(bad);
      await expect(qty).toHaveValue(bad);
      await expect(page.getByText("اكتب رقماً فقط")).toBeVisible();
    }
  });

  test("line items grid: adding and removing a line changes the totals; a blank quantity shows its error under the line", async ({ page }) => {
    await page.goto("/design/components");
    const total = page.locator("tfoot").first();
    await expect(total).toContainText("12");
    await expect(page.getByText("الكمية مطلوبة")).toBeVisible();
    await page.getByRole("button", { name: "أضف سطراً" }).click();
    await expect(total).toContainText("13");
    // focus follows the add: the new line's first control
    await expect(page.locator("tbody tr").filter({ hasText: "صنف جديد" }).locator("input,button").first()).toBeFocused();
    await expect(page.getByRole("status").filter({ hasText: "أُضيف سطر" })).toHaveCount(1);
    await page.getByRole("button", { name: "حذف سكر الأمل 1 كيلو" }).first().click();
    await expect(total).toContainText("1");
    await expect(page.getByRole("status").filter({ hasText: "حُذف سطر" })).toHaveCount(1);
    // after the removal focus is on a line control, not lost on the page body
    expect(await page.evaluate(() => document.activeElement?.tagName)).not.toBe("BODY");
  });

  test("totals row (m3-1): th and td carry the same top border; on a phone the totals card is as wide as the line cards", async ({ page }) => {
    await page.goto("/design/components");
    const foot = page.locator("tfoot.mz-table__foot").first();
    const borders = await foot.locator("th, td").evaluateAll((els) => els.map((el) => { const s = getComputedStyle(el); return `${s.borderTopWidth} ${s.borderTopStyle} ${s.borderTopColor}`; }));
    expect(new Set(borders).size).toBe(1);
    expect(borders[0]).toMatch(/^1px solid /);
    await page.setViewportSize({ width: 390, height: 844 });
    const widths = await page.locator("tfoot.mz-table__foot").first().evaluate((el) => {
      const table = el.closest("table")!;
      const line = table.querySelector("tbody tr")!;
      return { foot: el.getBoundingClientRect().width, line: line.getBoundingClientRect().width };
    });
    expect(Math.abs(widths.foot - widths.line)).toBeLessThan(1);
  });

  test("danger confirmation: the confirm button stays off until a reason is typed", async ({ page }) => {
    await page.goto("/design/components");
    await clickHydrated(page.getByRole("button", { name: "نافذة خطرة بسبب" }));
    const dlg = page.getByRole("dialog");
    const confirm = dlg.getByRole("button", { name: "اعكس القيد" });
    await expect(confirm).toBeDisabled();
    await dlg.getByLabel("سبب العكس").fill("خطأ في المبلغ");
    await expect(confirm).toBeEnabled();
  });

  test("390px: no horizontal overflow", async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto("/design/components");
    await expect(page.getByRole("heading", { name: "المكونات المشتركة" })).toBeVisible();
    const over = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    expect(over).toBeLessThanOrEqual(0);
  });

  for (const [size, viewport] of [["desktop", { width: 1280, height: 900 }], ["mobile", { width: 390, height: 844 }]] as const) {
    test(`screenshot: shared components ${size}`, async ({ page }) => {
      mkdirSync(DIR, { recursive: true });
      await page.setViewportSize(viewport);
      await page.goto("/design/components");
      await expect(page.getByRole("heading", { name: "المكونات المشتركة" })).toBeVisible();
      await page.evaluate(() => document.fonts.ready);
      await page.addStyleTag({ content: 'nav[aria-label="التنقل السفلي"] { display: none !important; }' });
      await page.screenshot({ path: `${DIR}/16-shared-components-${size}.png`, fullPage: true });
    });
  }
});

// C3-2 on a phone. The project's Playwright has no WebKit (the Chrome channel only: the browser CDN is unreachable), so this is
// mobile Chromium emulation (Pixel 7: touch, mobile viewport); the masking itself is covered table-driven in dates.test.ts.
const { defaultBrowserType, ...pixel } = devices["Pixel 7"];
void defaultBrowserType; // a describe block may not pick the browser; the project's Chrome channel stays
test.describe("date field on a phone (mobile Chromium emulation)", () => {
  test.use(pixel);

  test("digits only: 25122026 becomes 25/12/2026 as it is typed, the value is ISO, and no error shows while typing", async ({ page }) => {
    await page.goto("/design/components");
    const field = page.getByLabel("تاريخ التسليم", { exact: true });
    await field.tap();
    await field.pressSequentially("2");
    await expect(page.getByText("اكتب التاريخ هكذا")).toHaveCount(0); // not on the first keystroke
    await field.pressSequentially("512");
    await expect(field).toHaveValue("25/12");
    await field.pressSequentially("2026");
    await expect(field).toHaveValue("25/12/2026");
    await expect(page.getByTestId("due-date-value")).toHaveText("القيمة: 2026-12-25");
    await field.press("Backspace");
    await expect(page.getByTestId("due-date-value")).toHaveText("القيمة: —"); // an unfinished date is never kept as the old one
    await field.blur();
    await expect(page.getByText("اكتب التاريخ هكذا")).toBeVisible(); // checked when the field is left
  });

  test("pasted forms and Arabic digits are accepted; 31/02 and a date outside min/max are refused with a field error", async ({ page }) => {
    await page.goto("/design/components");
    const field = page.getByLabel("تاريخ التسليم", { exact: true });
    for (const [text, iso] of [["25-12-2026", "2026-12-25"], ["25.12.2026", "2026-12-25"], ["٢٥/١٢/٢٠٢٦", "2026-12-25"], ["1/2/2026", "2026-02-01"]]) {
      await field.fill(text);
      await expect(page.getByTestId("due-date-value")).toHaveText(`القيمة: ${iso}`);
    }
    await field.fill("31/02/2026");
    await field.blur();
    await expect(page.getByText("هذا التاريخ غير موجود")).toBeVisible();
    await expect(field).toHaveAttribute("aria-invalid", "true");
    const note = await field.getAttribute("aria-describedby");
    await expect(page.locator(`[id="${note}"]`)).toContainText("هذا التاريخ غير موجود");
    await field.fill("01/01/2028");
    await field.blur();
    await expect(page.getByText("لا يكون بعد 31/12/2027")).toBeVisible();
  });

  test("the calendar button opens the native picker, and the picked date is written back as day/month/year", async ({ page }) => {
    await page.goto("/design/components");
    await page.evaluate(() => {
      (window as unknown as { picked: number }).picked = 0;
      HTMLInputElement.prototype.showPicker = function () { (window as unknown as { picked: number }).picked++; };
    });
    const button = page.getByRole("button", { name: "اختر من التقويم — تاريخ التسليم" });
    await button.scrollIntoViewIfNeeded();
    const box = await button.boundingBox();
    expect(box!.height).toBeGreaterThanOrEqual(44); // touch target
    await page.touchscreen.tap(box!.x + box!.width / 2, box!.y + box!.height / 2); // a finger lands on the native input lying over the button
    await expect.poll(() => page.evaluate(() => (window as unknown as { picked: number }).picked)).toBe(1);
    await button.focus();
    await page.keyboard.press("Enter"); // keyboard: the button itself opens the picker
    await expect.poll(() => page.evaluate(() => (window as unknown as { picked: number }).picked)).toBe(2);
    // what the native picker does when a day is chosen: sets the date input and fires input/change
    await page.getByLabel("تاريخ التسليم", { exact: true }).locator("xpath=..").locator('input[type="date"]').fill("2026-12-31");
    await expect(page.getByLabel("تاريخ التسليم", { exact: true })).toHaveValue("31/12/2026");
    await expect(page.getByTestId("due-date-value")).toHaveText("القيمة: 2026-12-31");
  });

  test("date range: an end before the start is refused", async ({ page }) => {
    await page.goto("/design/components");
    await page.getByLabel("إلى تاريخ", { exact: true }).fill("30/11/2026");
    await expect(page.getByText("تاريخ البداية بعد تاريخ النهاية")).toBeVisible();
  });

});

test.describe("editable tables in the gallery", () => {
  test("the gallery shows an editable table with its grid width and a quantity over its unit (gridFrom, qty size)", async ({ page }) => {
    await page.goto("/design/components");
    await expect(page.getByRole("heading", { name: "جدول قابل للتحرير (gridFrom)" })).toBeVisible();
    await expect(page.getByRole("table", { name: "سطور مثال" })).toHaveClass(/mz-table--grid-md/);
  });
});
