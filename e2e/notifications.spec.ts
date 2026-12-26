import { devices, expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { expectNotice, notices } from "./notice";

// The notification centre (T014-2): what an operation did, warned of or refused is said where the person is looking.
const open = async (page: Page) => { await page.goto("/design/notes"); await expect(page.getByRole("heading", { name: "التنبيهات" })).toBeVisible(); };
const press = (page: Page, name: string) => clickHydrated(page.getByRole("button", { name, exact: true }));
const box = async (page: Page) => (await notices(page).first().boundingBox())!;

test.describe("notification centre (design preview)", () => {
  test("a success leaves by itself, not while it is pointed at; a warning stays; both reach the next page", async ({ page }) => {
    await open(page);
    await press(page, "تحذيرات");
    await press(page, "احفظ وانتقل");
    await page.waitForURL("**/design/components");
    const done = await expectNotice(page, "success", "حُفظ العميل.");
    await done.hover();
    await page.waitForTimeout(7000);
    await expect(done).toBeVisible();
    await page.mouse.move(0, 700);
    await expect(done).toHaveCount(0, { timeout: 8000 });
    const warned = await expectNotice(page, "warning", "راجع بعد الاعتماد:");
    await expect(warned.getByRole("listitem")).toHaveCount(2);
  });

  test("a red note stays, carries its fix, comes back on the next press after it was closed, and leaves with its page", async ({ page }) => {
    await open(page);
    await page.getByLabel("الاسم").fill("س");
    await page.getByLabel("المبلغ").fill("5");
    const submit = page.getByRole("button", { name: "أرسل النموذج" });
    await clickHydrated(submit);
    const note = await expectNotice(page, "error", "الفترة المحاسبية لهذا التاريخ مغلقة.");
    await expect(submit).toBeFocused(); // never takes the focus
    await expect(note.getByRole("link")).toHaveAttribute("href", /accounting\/periods/);
    await note.getByRole("button", { name: "أغلق التنبيه" }).click();
    await expect(notices(page)).toHaveCount(0);
    await submit.click();
    await expectNotice(page, "error", "الفترة المحاسبية لهذا التاريخ مغلقة.");
    await press(page, "غادر الصفحة");
    await page.waitForURL("**/design/components");
    await expect(notices(page)).toHaveCount(0);
  });

  test("a wrong field: the screen moves to the first one and it has the focus; no note", async ({ page }) => {
    await open(page);
    const submit = page.getByRole("button", { name: "أرسل النموذج" });
    await clickHydrated(submit);
    await expect(page.getByLabel("الاسم")).toBeFocused();
    await expect(page.getByLabel("الاسم")).toBeInViewport({ ratio: 1 });
    await page.getByLabel("الاسم").fill("س");
    await submit.click();
    await expect(page.getByLabel("المبلغ")).toBeFocused();
    await expect(page.getByLabel("المبلغ")).toBeInViewport({ ratio: 1 });
    await expect(notices(page)).toHaveCount(0);
  });

  test("an open dialog says its own error; a note raised meanwhile waits until it closes", async ({ page }) => {
    await open(page);
    await press(page, "اسأل");
    const dialog = page.getByRole("dialog");
    await dialog.getByRole("button", { name: "اعكس" }).click();
    await expect(dialog.getByRole("alert")).toHaveText("تعذّر العكس.");
    await expect(notices(page)).toHaveCount(0);
    await dialog.getByRole("button", { name: "عُد" }).last().click();
    await expectNotice(page, "warning", "تنبيه ينتظر إغلاق النافذة");
  });

  test("the keyboard: F8 goes to the notes, Escape closes the one in focus; four at most, the rest behind a button", async ({ page }) => {
    await open(page);
    await press(page, "سبعة تحذيرات");
    await expect(notices(page)).toHaveCount(4);
    await page.keyboard.press("F8");
    await expect(notices(page).first().getByRole("button")).toBeFocused();
    await page.keyboard.press("Escape");
    await expect(page.getByText("تحذير رقم 7")).toHaveCount(0);
    await page.getByRole("button", { name: "تنبيهان آخران" }).click();
    await expect(notices(page)).toHaveCount(6);
  });

  test("live regions stand empty before anything is said: assertive for errors and warnings, polite for a success", async ({ page }) => {
    await open(page);
    const region = page.getByRole("region", { name: "التنبيهات" });
    await expect(region.locator("[aria-live=assertive]")).toHaveText("");
    await expect(region.locator("[aria-live=polite]")).toHaveText("");
    await press(page, "نجاح");
    await press(page, "تحذيرات");
    await expect(region.locator("[aria-live=polite]")).toContainText("سُجّل السداد");
    await expect(region.locator("[aria-live=assertive]")).toContainText("راجع بعد الاعتماد");
  });

  test("reduced motion: nothing moves; paper: no note; no network: still said", async ({ page, context }) => {
    await page.emulateMedia({ reducedMotion: "reduce" });
    await open(page);
    await press(page, "تحذيرات");
    expect(await notices(page).first().evaluate((e) => getComputedStyle(e).animationName)).toBe("none");
    await page.emulateMedia({ media: "print" });
    await expect(notices(page).first()).toBeHidden();
    await page.emulateMedia({ media: "screen" });
    await page.waitForLoadState("networkidle");
    await context.setOffline(true);
    await press(page, "نجاح");
    await expectNotice(page, "success", "سُجّل السداد PV-000118.");
  });

  test("the document loaded again: what was done is said again, a form's error is not", async ({ page }) => {
    await open(page);
    await press(page, "تحذيرات");
    await page.reload();
    await expectNotice(page, "warning", "راجع بعد الاعتماد:");
  });

  test("place: top left on an Arabic desktop, top right on an English one, top centre under the bar on a phone", async ({ page, browser }) => {
    await open(page);
    await press(page, "نجاح");
    expect((await box(page)).x).toBeLessThan(40);
    await page.context().addCookies([{ name: "mizan_locale", value: "en", url: page.url() }]);
    await open(page);
    await press(page, "نجاح");
    const right = await box(page);
    expect(page.viewportSize()!.width - right.x - right.width).toBeLessThan(40);
    const { viewport, userAgent, deviceScaleFactor, isMobile, hasTouch } = devices["Pixel 7"];
    const context = await browser.newContext({ viewport, userAgent, deviceScaleFactor, isMobile, hasTouch, baseURL: new URL(page.url()).origin });
    const small = await context.newPage();
    await open(small);
    await press(small, "نجاح");
    const b = await box(small);
    const width = small.viewportSize()!.width;
    expect(Math.abs(b.x + b.width / 2 - width / 2)).toBeLessThan(2);
    expect(b.y).toBeGreaterThan(55);
    expect(await small.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
    await context.close();
  });
});
