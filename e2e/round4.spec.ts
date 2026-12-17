import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { pickOption, selectField } from "./search-select";

// T003 9a fix round 4: a request that never answers (m3-5, m3-6) and the labels re-pricing failure on the real path (m3-8).

/** Server actions are POSTs carrying a Next-Action header: hold them for ever, as a dead connection would. */
async function hangServerActions(page: Page) {
  await page.route("**/*", (route) => {
    const req = route.request();
    if (req.method() === "POST" && req.headers()["next-action"]) return; // never fulfilled
    return route.fallback();
  });
}

test.describe("a request that never answers", () => {
  test("gallery: a pending dialog says there is no answer yet after a minute and can then be closed", async ({ page }) => {
    await page.clock.install();
    await page.goto("/design/components");
    await clickHydrated(page.getByRole("button", { name: "نافذة قيد الحفظ" }));
    const dlg = page.getByRole("dialog");
    await page.keyboard.press("Escape");
    await page.keyboard.press("Escape");
    await expect(dlg).toBeVisible();
    await expect(dlg.getByText("لم يصل رد بعد")).toHaveCount(0);
    await page.clock.fastForward("01:01");
    await expect(dlg.getByText("لم يصل رد بعد")).toBeVisible();
    await expect(dlg.getByRole("button", { name: "إلغاء" }).last()).toBeEnabled();
    await page.keyboard.press("Escape");
    await expect(dlg).toHaveCount(0);
  });

  test("bulk price update: after a minute without an answer the list is locked as outcome unknown, the dialog closes, and the lock survives a reload", async ({ page }) => {
    await page.clock.install();
    await hangServerActions(page);
    await page.goto("/design/inventory/price-lists?bulk=1");
    const dlg = page.getByRole("dialog");
    await dlg.getByRole("button", { name: "طبّق التحديث" }).click();
    await expect(dlg.getByRole("button", { name: "ارجع وعدّل" })).toBeDisabled(); // in flight: no way out yet
    await page.clock.fastForward("01:01");
    await expect(dlg.getByText("لم يصل رد بعد")).toBeVisible();
    await expect(dlg.getByText("لا نعرف إن كان التحديث قد طُبّق")).toBeVisible();
    await page.keyboard.press("Escape");
    await expect(dlg).toHaveCount(0);
    await page.getByRole("button", { name: "تحديث جماعي للأسعار" }).click();
    await expect(page.getByRole("dialog").getByText("لم نتأكد من نتيجة تحديث سابق")).toBeVisible();
    // m3-6: the guard is kept for the tab, so Back, a client navigation or a reload does not forget it
    await page.goto("/design/inventory/price-lists?bulk=1");
    await expect(page.getByRole("dialog").getByText("لم نتأكد من نتيجة تحديث سابق")).toBeVisible();
    await expect(page.getByRole("dialog").getByRole("button", { name: "طبّق التحديث" })).toBeDisabled();
  });
});

test.describe("labels: re-pricing through the real request path (m3-8)", () => {
  for (const [what, answer] of [
    ["a 500 that is not JSON", { status: 500, contentType: "text/html", body: "<h1>Internal Server Error</h1>" }],
    ["a refusal", { status: 200, contentType: "application/json", body: JSON.stringify({ ok: false, code: "FORBIDDEN" }) }],
  ] as const) {
    test(`${what}: the branch goes back, the banner says the prices are still from the main branch, Print stays on`, async ({ page }) => {
      let calls = 0;
      await page.route("**/api/inventory/lookup**", (route) => { calls++; return route.fulfill(answer); });
      await page.goto("/design/inventory/labels?layout=a4-3x8&live=1");
      const branch = selectField(page.getByRole("main"), "الفرع");
      await expect(branch).toHaveValue(/.+/);
      const before = await branch.inputValue();
      await pickOption(branch, "فرع الخرطوم");
      await expect(page.getByRole("alert").filter({ hasText: "تعذّر تحديث الأسعار" })).toContainText("بقيت الأسعار من قائمة «قطاعي» لفرع «الفرع الرئيسي»");
      expect(calls).toBeGreaterThan(0);
      await expect(branch).toHaveValue(before);
      await expect(page.getByTestId("label-priced-from")).toContainText("الفرع الرئيسي");
      await expect(page.getByRole("button", { name: "اطبع الملصقات" })).toBeEnabled();
    });
  }

  test("an answer: the labels take the branch's prices and the summary names the branch", async ({ page }) => {
    await page.route("**/api/inventory/lookup**", (route) => {
      const q = new URL(route.request().url()).searchParams.get("q") ?? "";
      const units: Record<string, { itemUnitId: string; amount: string | null }[]> = {
        SUG1: [{ itemUnitId: "aaaaaaaa-0000-4000-8000-000000000201", amount: "1750" }, { itemUnitId: "aaaaaaaa-0000-4000-8000-000000000202", amount: "36000" }],
        RICE5: [{ itemUnitId: "aaaaaaaa-0000-4000-8000-000000000203", amount: "9900" }],
        OIL1: [{ itemUnitId: "aaaaaaaa-0000-4000-8000-000000000204", amount: null }],
      };
      const items = (units[q] ?? []).length === 0 ? [] : [{
        id: q, code: q, nameAr: q, nameEn: null, kind: "stock", priceCurrency: "SDG", isWeighed: false, scaleCode: null, match: "code", matchedItemUnitId: null,
        units: units[q].map((u) => ({ itemUnitId: u.itemUnitId, unitId: "u", nameAr: "حبة", factor: "1", barcodes: [], price: u.amount === null ? null : { amount: u.amount, native: u.amount, currency: "SDG", source: "branch" } })),
      }];
      return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ ok: true, data: { items, warnings: [] }, warnings: [] }) });
    });
    await page.goto("/design/inventory/labels?layout=a4-3x8&live=1");
    await pickOption(selectField(page.getByRole("main"), "الفرع"), "فرع الخرطوم");
    await expect(page.getByTestId("label-priced-from")).toContainText("فرع الخرطوم");
    await expect(page.getByText("1,750").first()).toBeVisible();
    await expect(page.getByRole("button", { name: "اطبع الملصقات" })).toBeEnabled();
  });
});

// Fix round 5: DateInput follows its parent, keeps errors for blur/submit, survives IME composition, gives focus back (m4-1, m4-2, m4-4, m4-5).
test.describe("date field (round 5)", () => {
  test("a new value from the parent replaces an unfinished entry; clearing it from outside or a form reset hides the old error (m4-1)", async ({ page }) => {
    await page.goto("/design/components");
    const field = page.getByLabel("تاريخ التسليم", { exact: true });
    await field.fill("25/1");
    await field.blur();
    await expect(page.getByText("اكتب التاريخ هكذا")).toBeVisible();
    await page.getByRole("button", { name: "ضع تاريخاً من الخارج" }).click();
    await expect(field).toHaveValue("01/07/2026");
    await expect(page.getByText("اكتب التاريخ هكذا")).toHaveCount(0);
    await field.fill("25/12/2026");
    await page.getByRole("button", { name: "امسح التاريخ" }).click();
    await expect(field).toHaveValue("");
    await expect(page.getByTestId("due-date-value")).toHaveText("القيمة: —");
    await field.fill("31/02/2026");
    await field.blur();
    await expect(page.getByText("هذا التاريخ غير موجود")).toBeVisible();
    await page.getByRole("button", { name: "أعد النموذج" }).click();
    await expect(page.getByText("هذا التاريخ غير موجود")).toHaveCount(0);
    await expect(field).toHaveValue("");
  });

  test("after the field was left once, a new keystroke does not bring an error back; leaving it again does (m4-2)", async ({ page }) => {
    await page.goto("/design/components");
    const field = page.getByLabel("تاريخ التسليم", { exact: true });
    await field.fill("25/12/2026");
    await field.blur();
    await field.focus();
    await field.press("Control+a");
    await field.pressSequentially("0");
    await expect(page.getByText("اكتب التاريخ هكذا")).toHaveCount(0);
    await field.blur();
    await expect(page.getByText("اكتب التاريخ هكذا")).toBeVisible();
    await field.focus();
    await field.fill("25/12/2026"); // a fix clears the error at once
    await expect(page.getByText("اكتب التاريخ هكذا")).toHaveCount(0);
  });

  test("typing through an input method (composition) is not reshaped half-way (m4-4)", async ({ page }) => {
    await page.goto("/design/components");
    const field = page.getByLabel("تاريخ التسليم", { exact: true });
    // hydrated first (a composition before React attaches never reaches it): a typed date reaches the parent, then the field is cleared
    await field.fill("25/12/2026");
    await expect(page.getByTestId("due-date-value")).toHaveText("القيمة: 2026-12-25");
    await field.fill("");
    await field.focus();
    const cdp = await page.context().newCDPSession(page);
    await cdp.send("Input.imeSetComposition", { text: "٢", selectionStart: 1, selectionEnd: 1 });
    await cdp.send("Input.imeSetComposition", { text: "٢٥", selectionStart: 2, selectionEnd: 2 });
    await cdp.send("Input.insertText", { text: "٢٥" });
    await expect(field).toHaveValue("25");
    await field.pressSequentially("122026");
    await expect(field).toHaveValue("25/12/2026");
  });

  test("after a day is picked, focus goes back to the calendar button (the opener), not to the hidden picker input (m4-5, m5-1)", async ({ page }) => {
    await page.goto("/design/components");
    // the page is interactive (hydrated) once a typed date reaches the parent; a fill before that would not reach React
    await page.getByLabel("تاريخ التسليم", { exact: true }).fill("25/12/2026");
    await expect(page.getByTestId("due-date-value")).toHaveText("القيمة: 2026-12-25");
    await page.getByRole("heading", { name: "المكونات المشتركة" }).click(); // focus elsewhere first
    const native = page.getByLabel("تاريخ التسليم", { exact: true }).locator("xpath=..").locator('input[type="date"]');
    await native.fill("2026-12-31");
    await expect(page.getByTestId("due-date-value")).toHaveText("القيمة: 2026-12-31");
    // the opener keeps the screen-reader position and raises no keyboard on a phone (m5-1)
    await expect(page.getByRole("button", { name: "اختر من التقويم — تاريخ التسليم" })).toBeFocused();
  });

  test("m5-1: without showPicker the native control is typed into without focus jumping away; an out-of-range day is refused at once", async ({ page }) => {
    await page.goto("/design/components");
    const field = page.getByLabel("تاريخ التسليم", { exact: true });
    await field.fill("25/12/2026");
    await expect(page.getByTestId("due-date-value")).toHaveText("القيمة: 2026-12-25");
    await page.evaluate(() => { Object.defineProperty(HTMLInputElement.prototype, "showPicker", { value: undefined, configurable: true }); });
    // keyboard path: the button calls openPicker, which (no showPicker) makes the native control reachable and focuses it
    await page.getByRole("button", { name: "اختر من التقويم — تاريخ التسليم" }).focus();
    await page.keyboard.press("Enter");
    const native = field.locator("xpath=..").locator('input[type="date"]');
    await expect(native).toBeFocused();
    await page.keyboard.type("03152027");
    await expect(native).toBeFocused();
    await expect(page.getByTestId("due-date-value")).toHaveText("القيمة: 2027-03-15");
    // a day after max (2027-12-31) from the picker: shown, refused with the field error, not given to the form
    await native.fill("2028-01-05");
    await expect(field).toHaveValue("05/01/2028");
    await expect(page.getByTestId("due-date-value")).toHaveText("القيمة: —");
    await expect(page.getByText("التاريخ لا يكون بعد 31/12/2027")).toBeVisible();
  });
});

test("totals line (m4-7): dark even when the last line has an error row above it", async ({ page }) => {
  await page.goto("/design/components");
  const th = page.locator("tfoot.mz-table__foot th").first();
  await expect(page.getByText("الكمية مطلوبة")).toBeVisible(); // the last line's error row sits right above the totals
  const png = (await th.screenshot()).toString("base64");
  const topRow = await page.evaluate(async (b64) => {
    const img = new Image(); img.src = `data:image/png;base64,${b64}`; await img.decode();
    const c = document.createElement("canvas"); c.width = img.width; c.height = img.height;
    const ctx = c.getContext("2d")!; ctx.drawImage(img, 0, 0);
    const d = ctx.getImageData(0, 0, img.width, 2).data; // the first two pixel rows
    let sum = 0; for (let i = 0; i < d.length; i += 4) sum += (d[i] + d[i + 1] + d[i + 2]) / 3;
    return sum / (d.length / 4);
  }, png);
  expect(topRow).toBeLessThan(150); // ink, not the light rule colour (~220)
});

test("a dialog left open on a page that Next hides does not block the next page, and is back on return (I4-1 audit)", async ({ page }) => {
  await page.goto("/design/components");
  await clickHydrated(page.getByRole("button", { name: "نافذة قيد الحفظ" }));
  await expect(page.getByRole("dialog")).toBeVisible();
  await page.evaluate(() => (window as unknown as { next: { router: { push: (u: string) => void } } }).next.router.push("/design/trial-balance"));
  await expect(page).toHaveURL(/\/design\/trial-balance$/);
  expect(await page.evaluate(() => document.querySelectorAll("dialog[open]").length)).toBe(0);
  await page.getByRole("link").first().focus(); // nothing is inert
  expect(await page.evaluate(() => document.activeElement?.tagName)).toBe("A");
  await page.goBack();
  await expect(page.getByRole("dialog").getByRole("heading", { name: "حفظ قيد التنفيذ" })).toBeVisible();
});

test("an approval dialog on a page that Next hides forgets the typed PIN: back on the page, the dialog is there and the PIN is empty (final fix wave, UI M-5)", async ({ page }) => {
  await page.goto("/design/inventory/stock/write-off-draft?as=store&approval=1");
  const dlg = page.getByRole("dialog");
  await dlg.getByLabel("رمز PIN للمعتمِد").fill("4321");
  await expect(dlg.getByLabel("رمز PIN للمعتمِد")).toHaveValue("4321");
  await page.evaluate(() => (window as unknown as { next: { router: { push: (u: string) => void } } }).next.router.push("/design/trial-balance"));
  await expect(page).toHaveURL(/\/design\/trial-balance$/);
  await page.goBack();
  await expect(page.getByRole("dialog").getByLabel("رمز PIN للمعتمِد")).toBeVisible();
  await expect(page.getByRole("dialog").getByLabel("رمز PIN للمعتمِد")).toHaveValue("");
});
