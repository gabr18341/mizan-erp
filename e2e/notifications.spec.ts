import { devices, expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated, hydrated } from "./hydration";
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

  test("the keyboard: F8 goes to the notes, Escape closes the one in focus and gives the focus back; three at most, the rest behind a button", async ({ page }) => {
    await open(page);
    await press(page, "سبعة تحذيرات");
    await expect(notices(page)).toHaveCount(3);
    await page.keyboard.press("F8");
    await expect(notices(page).first().getByRole("button")).toBeFocused();
    await page.keyboard.press("Escape");
    await expect(page.getByText("تحذير رقم 7")).toHaveCount(0);
    await expect(page.getByRole("button", { name: "سبعة تحذيرات" })).toBeFocused();
    await page.getByRole("button", { name: "3 ملاحظات أخرى" }).click();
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

// Fix round 1 (two reviews of PR #72): each case over the shared pieces, on /design/notes/cases.
test.describe("a failure is said every time it happens (ruling 1)", () => {
  const cases = "/design/notes/cases";
  const close = async (page: Page) => { await notices(page).getByRole("button", { name: "أغلق التنبيه" }).first().click(); await expect(notices(page)).toHaveCount(0); };
  const upload = (page: Page) => page.getByLabel("ملف").setInputFiles({ name: "a.txt", mimeType: "text/plain", buffer: Buffer.from("x") });
  const table: [string, (page: Page) => Promise<unknown>, string][] = [
    ["a plain button", (p) => press(p, "زر عادي"), "تعذّر الإجراء."],
    ["a dialog that closes with the answer", async (p) => { await press(p, "ألغِ المستند"); await p.getByRole("dialog").getByRole("button", { name: "نعم" }).click(); }, "تعذّر الإلغاء."],
    ["a request that is lost", (p) => press(p, "طلب ضائع"), "تعذّر الاتصال"],
    ["a chosen file", upload, "نوع الملف غير مقبول."],
    ["a form", (p) => press(p, "أرسل ب"), "راجع الحقول المعلّمة"],
  ];
  for (const [what, fail, said] of table) test(`${what}: refused, closed, refused with the same sentence: said again`, async ({ page }) => {
    await page.goto(cases);
    await hydrated(page.getByRole("button", { name: "زر عادي" })); // a file chosen before React is there would go unheard
    for (let i = 0; i < 3; i++) {
      await fail(page);
      await expectNotice(page, "error", said);
      await close(page);
    }
  });

  test("a new failure is said alone: what stands and was closed stays closed; a code the screen words itself is said each time", async ({ page }) => {
    await page.goto(cases);
    await press(page, "أخفق أولاً");
    await expect(notices(page)).toHaveCount(2);
    await notices(page).getByRole("button", { name: "أغلق التنبيه" }).first().click();
    await close(page);
    for (let i = 0; i < 2; i++) {
      await press(page, "أخفق ثانياً");
      await expectNotice(page, "error", "الخطأ الثاني.");
      await expect(notices(page)).toHaveCount(1);
      await close(page);
    }
    // a form sent on the same page does not bring them back either
    await press(page, "أرسل ب");
    await expectNotice(page, "error", "راجع الحقول المعلّمة");
    await expect(notices(page)).toHaveCount(1);
    await close(page);
    for (let i = 0; i < 2; i++) { await press(page, "ملف كبير"); await expectNotice(page, "error", "الملف أكبر من المسموح."); await close(page); }
  });

  test("count sheet, «أرسل للمراجعة» with a refused number: said at every press", async ({ page }) => {
    await page.goto("/design/inventory/stock/count-sheet");
    await expect(page.getByTestId("count-progress")).toBeVisible();
    await page.getByLabel(/^المعدود — دقيق 25 كيلو/).fill("1.2345");
    for (let i = 0; i < 3; i++) {
      await press(page, "أرسل للمراجعة");
      await expectNotice(page, "error", /دقيق 25 كيلو/);
      await close(page);
    }
  });

  test("«check the marked fields»: silent only for the form that has just moved to its own mark", async ({ page }) => {
    await page.goto(cases);
    await press(page, "أرسل أ");
    await expect(page.getByLabel("حقل أ")).toBeFocused();
    await expect(notices(page)).toHaveCount(0);
    // the mark of the first form does not answer for the second
    await press(page, "أرسل ب");
    await expectNotice(page, "error", "راجع الحقول المعلّمة");
    await expect(page.getByRole("button", { name: "أرسل ب" })).toBeFocused();
    // nor does a mark on the page that was left (Next keeps it, hidden)
    await press(page, "إلى الصفحة الأخرى");
    await page.waitForURL("**/cases/other");
    await expect(notices(page)).toHaveCount(0);
    await press(page, "أرسل ب");
    await expectNotice(page, "error", "راجع الحقول المعلّمة");
  });

  test("raised under an open dialog: said inside it, and on the page once it is closed", async ({ page }) => {
    await page.goto(cases);
    await press(page, "افتح النافذة");
    const dialog = page.getByRole("dialog");
    await dialog.getByRole("button", { name: "نفّذ" }).click();
    await expect(dialog.getByRole("alert").filter({ hasText: "اختر موظفاً" })).toBeVisible();
    await expect(dialog.getByRole("alert").filter({ hasText: "خطأ من جواب." })).toBeVisible();
    await expect(notices(page)).toHaveCount(0);
    await dialog.getByRole("button", { name: "عُد" }).last().click();
    await expectNotice(page, "error", "اختر موظفاً");
  });
});

test.describe("orange notes name their document and are not lost (ruling 2)", () => {
  test("390 x 664: five documents' warnings: newest on top, two behind the button, everything reached by scrolling the stack", async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 664 });
    await page.goto("/design/notes/cases");
    // pressed from the script: the notes themselves cover these sample buttons on so small a screen
    await hydrated(page.getByRole("button", { name: "تحذيرات 1" }));
    for (let n = 1; n <= 5; n++) await page.getByRole("button", { name: `تحذيرات ${n}` }).evaluate((e: HTMLElement) => e.click());
    await expect(notices(page)).toHaveCount(3);
    const tops = async () => Promise.all((await notices(page).all()).map(async (x) => [(await x.boundingBox())!.y, (await x.locator(".mz-note__doc").innerText()).trim()] as const));
    expect((await tops()).sort((a, b) => a[0] - b[0]).map((x) => x[1])).toEqual(["INV-MAIN-000155", "INV-MAIN-000154", "INV-MAIN-000153"]);
    await page.getByRole("button", { name: "ملاحظتان أخريان" }).click();
    await expect(notices(page)).toHaveCount(5);
    const stack = page.getByRole("region", { name: "التنبيهات" });
    const box = (await stack.boundingBox())!;
    expect(box.y + box.height).toBeLessThanOrEqual(664);
    const last = notices(page).filter({ hasText: "INV-MAIN-000151" });
    await last.getByRole("button", { name: "أغلق التنبيه" }).scrollIntoViewIfNeeded();
    await expect(last.getByRole("button", { name: "أغلق التنبيه" })).toBeInViewport();
    // the same document and operation: the newer answer takes the older one's place, on top
    await stack.evaluate((e) => e.scrollTo(0, 0));
    await page.getByRole("button", { name: "تحذير أحدث 1" }).evaluate((e: HTMLElement) => e.click());
    await expect(notices(page).filter({ hasText: "INV-MAIN-000151" })).toHaveCount(1);
    await expect(notices(page).filter({ hasText: "INV-MAIN-000151" })).toContainText("جواب أحدث");
    await expect(notices(page).filter({ hasText: "INV-MAIN-000152" }).getByRole("link")).toHaveAttribute("href", /n=2/);
  });
});

test("a success with the keyboard focus stays though the pointer passes over it", async ({ page }) => {
  await open(page);
  await press(page, "نجاح");
  await page.keyboard.press("F8");
  const note = notices(page, "success");
  await note.hover();
  await page.mouse.move(600, 700);
  await page.waitForTimeout(10_000);
  await expect(note).toBeVisible();
  expect(await note.evaluate((e) => e.contains(document.activeElement))).toBe(true);
});

test("a page read again that never answers: the button is given back after 15 seconds, with a note and a way to load the page", async ({ page }) => {
  test.setTimeout(60_000);
  await page.goto("/design/notes/cases");
  await page.waitForLoadState("networkidle");
  await page.route("**/design/notes/cases**", (route) => (route.request().headers()["rsc"] ? undefined : route.continue()));
  const read = page.getByRole("button", { name: "اقرأ الصفحة" });
  await clickHydrated(read);
  await expect(read).toHaveAttribute("aria-busy", "true");
  await expectNotice(page, "warning", "تعذّر تحديث الصفحة", { timeout: 20_000 });
  await expect(read).not.toHaveAttribute("aria-busy", "true");
  // its button loads the page, and the note is not said again on the fresh one
  await page.unroute("**/design/notes/cases**");
  await Promise.all([page.waitForEvent("load"), notices(page, "warning").getByRole("button", { name: "أعد تحميل الصفحة" }).click()]);
  await hydrated(read);
  await page.waitForTimeout(500);
  await expect(notices(page)).toHaveCount(0);
});

test("a page read again that answers after the note: the note goes", async ({ page }) => {
  test.setTimeout(60_000);
  await page.goto("/design/notes/cases");
  await page.waitForLoadState("networkidle");
  await page.route("**/design/notes/cases**", async (route) => { if (route.request().headers()["rsc"]) await new Promise((r) => setTimeout(r, 18_000)); await route.continue(); });
  await clickHydrated(page.getByRole("button", { name: "اقرأ الصفحة" }));
  await expectNotice(page, "warning", "تعذّر تحديث الصفحة", { timeout: 20_000 });
  await expect(notices(page)).toHaveCount(0, { timeout: 15_000 });
});

test("a success that names its document by a link stays 9 seconds, as every note with a link", async ({ page }) => {
  await page.goto("/design/notes/cases");
  await press(page, "نجاح بمستند");
  await page.mouse.move(600, 700);
  await page.waitForTimeout(7_500);
  await expect(notices(page, "success")).toBeVisible();
  await expect(notices(page, "success")).toHaveCount(0, { timeout: 4_000 });
});
