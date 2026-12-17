import { expect, test, type Page } from "@playwright/test";

// The till over the design preview's sample data (/design/pos: its own IndexedDB database, no server): the product browser, the cart
// lines' stepper, undo, emptying the cart, the scanner flow, and no page-wide sideways scroll on a phone.
const SCAN = "امسح الباركود أو ابحث عن صنف (F1)";

async function open(page: Page, query = "") {
  await page.goto(`/design/pos${query}`);
  await expect(page.getByLabel(SCAN)).toBeVisible({ timeout: 30_000 });
}
const lines = (page: Page) => page.getByRole("list").filter({ has: page.getByRole("button", { name: /^احذف / }) }).getByRole("listitem");
const total = (page: Page) => page.getByTestId("pos-total");
const card = (page: Page, name: RegExp) => page.getByRole("group", { name: "الأصناف", exact: true }).getByRole("button", { name }).first();

test.describe("till design preview", () => {
  test("a card adds an item with no barcode; the stepper, undo and emptying the cart", async ({ page }) => {
    await open(page, "?empty=1");
    await expect(lines(page)).toHaveCount(0);

    // «خبز بلدي» has no barcode: a card is the way to sell it
    await card(page, /خبز بلدي/).click();
    await card(page, /خبز بلدي/).click();
    await expect(lines(page)).toHaveCount(1);
    await expect(page.getByLabel("كمية خبز بلدي", { exact: true })).toHaveValue("2");
    await expect(total(page)).toContainText("300.00");

    await page.getByRole("button", { name: "زد خبز بلدي" }).click();
    await expect(page.getByLabel("كمية خبز بلدي", { exact: true })).toHaveValue("3");
    await page.getByRole("button", { name: "أنقص خبز بلدي" }).click();
    await expect(page.getByLabel("كمية خبز بلدي", { exact: true })).toHaveValue("2");

    // the trash button removes the line; «تراجع» puts it back as it was
    await page.getByRole("button", { name: "احذف خبز بلدي" }).click();
    await expect(lines(page)).toHaveCount(0);
    await page.getByRole("button", { name: "تراجع" }).click();
    await expect(page.getByLabel("كمية خبز بلدي", { exact: true })).toHaveValue("2");
    await expect(total(page)).toContainText("300.00");

    // emptying the cart asks first
    await page.getByRole("button", { name: "إفراغ الفاتورة" }).click();
    const confirm = page.getByRole("dialog", { name: "إفراغ الفاتورة؟" });
    await confirm.getByRole("button", { name: "أفرغ الفاتورة" }).click();
    await expect(lines(page)).toHaveCount(0);
    await expect(total(page)).not.toContainText("300");
  });

  test("the scanner: a barcode in Arabic digits, then a code, keep the scan field focused", async ({ page }) => {
    await open(page, "?empty=1");
    const scan = page.getByLabel(SCAN);
    await scan.click();
    await scan.fill("٦٢٥١٠٠٠٠٠٠٠٥٩"); // fresh milk
    await scan.press("Enter");
    await expect(scan).toHaveValue("");
    await expect(scan).toBeFocused();
    await scan.fill("R-102"); // red lentils: no barcode, by code
    await scan.press("Enter");
    await expect(lines(page)).toHaveCount(2);
    await expect(scan).toBeFocused();
    await page.keyboard.press("F1");
    await expect(scan).toBeFocused();
  });

  test("«تراجع» waits while its button has the focus (a removal from the keyboard), then puts the line back", async ({ page }) => {
    test.setTimeout(30_000);
    await open(page);
    await page.getByRole("button", { name: "احذف خبز بلدي" }).focus();
    await page.keyboard.press("Enter");
    const undo = page.getByRole("button", { name: "تراجع" });
    await expect(undo).toBeFocused();
    await page.waitForTimeout(9_500); // longer than its 8 s
    await expect(undo).toBeVisible();
    await page.keyboard.press("Enter");
    await expect(page.getByLabel("كمية خبز بلدي", { exact: true })).toHaveValue("10");
    await expect(page.getByLabel(SCAN)).toBeFocused();
  });

  test("a second unit through the units button", async ({ page }) => {
    await open(page, "?empty=1");
    await page.getByRole("button", { name: /^اختر وحدة زيت فول سوداني/ }).click();
    await page.getByRole("dialog").getByRole("button", { name: /كرتونة/ }).click();
    await expect(page.getByLabel("كمية زيت فول سوداني 1 لتر (كرتونة)", { exact: true })).toHaveValue("1");
    await expect(total(page)).toContainText("75,000.00");
  });

  test("Enter on a name never adds: the matches are shown, the text stays selected, ArrowDown moves into them", async ({ page }) => {
    await open(page, "?empty=1");
    const scan = page.getByLabel(SCAN);
    await scan.click();
    await scan.fill("عدس"); // one name matches: shown, not added
    await scan.press("Enter");
    await expect(scan).toHaveValue("عدس");
    expect(await scan.evaluate((el: HTMLInputElement) => [el.selectionStart, el.selectionEnd])).toEqual([0, 3]);
    await expect(lines(page)).toHaveCount(0);
    await scan.fill("جم"); // several
    await scan.press("Enter");
    await expect(lines(page)).toHaveCount(0);
    await expect(scan).toBeFocused();
    await scan.press("ArrowDown");
    const first = card(page, /أرز بسمتي/);
    await expect(first).toBeFocused();
    await page.keyboard.press("Enter"); // Enter on a focused card still adds it
    await expect(page.getByLabel("كمية أرز بسمتي 1 كجم", { exact: true })).toHaveValue("1");
    await expect(first).toBeFocused();
  });

  test("a large catalogue: 120 cards, then «عرض المزيد»", async ({ page }) => {
    await open(page, "?empty=1&big=1");
    const cards = page.getByRole("group", { name: "الأصناف", exact: true }).locator(".mz-pos-card__add");
    await expect(cards).toHaveCount(120);
    await page.getByRole("button", { name: "عرض المزيد (120 من 614)" }).click();
    await expect(cards).toHaveCount(240);
    await page.getByLabel(SCAN).fill("G-0600"); // the last generated item, far past the first page
    await expect(cards).toHaveCount(1, { timeout: 5000 });
  });

  test("a phone: no page-wide sideways scroll, the bottom bar carries the total, a tap on a card does not scroll the page", async ({ page }) => {
    await page.setViewportSize({ width: 375, height: 812 });
    await open(page);
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(375);
    const toCart = page.getByRole("button", { name: "الفاتورة", exact: true });
    await expect(toCart).toBeVisible();
    await page.evaluate(() => window.scrollTo(0, 0));
    await card(page, /سكر كنانة/).click();
    await expect(page.getByLabel("كمية سكر كنانة 1 كجم", { exact: true })).toHaveValue("1");
    await page.waitForTimeout(600); // a smooth scroll would have moved by now
    expect(await page.evaluate(() => window.scrollY)).toBe(0);
    // «الفاتورة» scrolls to the cart without a history entry
    const before = await page.evaluate(() => history.length);
    await toCart.click();
    await expect.poll(() => page.evaluate(() => window.scrollY)).toBeGreaterThan(200);
    expect(await page.evaluate(() => history.length)).toBe(before);
    expect(page.url()).not.toContain("#");
  });
});

test.describe("till design preview on a touchscreen", () => {
  test.use({ hasTouch: true });

  test("a scan right after tapping a card lands in the scan field (ASCII and Arabic-Indic digits); the card is not pressed again", async ({ page }) => {
    await open(page, "?empty=1");
    const bread = card(page, /خبز بلدي/);
    await bread.tap();
    await expect(page.getByLabel("كمية خبز بلدي", { exact: true })).toHaveValue("1");
    await expect(bread).toBeFocused(); // a touch leaves the focus on the card (no soft keyboard)
    // a HID scanner: its keys, then Enter
    await page.keyboard.type("6251000000059");
    await page.keyboard.press("Enter");
    await expect(page.getByLabel("كمية لبن طازج 1 لتر", { exact: true })).toHaveValue("1");
    await expect(page.getByLabel("كمية خبز بلدي", { exact: true })).toHaveValue("1");
    // again, the scanner set to Arabic-Indic digits (real key events, as a keyboard layout sends them)
    await bread.tap();
    await expect(page.getByLabel("كمية خبز بلدي", { exact: true })).toHaveValue("2");
    const cdp = await page.context().newCDPSession(page);
    for (const ch of "٦٢٥١٠٠٠٠٠٠٠٥٩") {
      await cdp.send("Input.dispatchKeyEvent", { type: "keyDown", key: ch, text: ch, unmodifiedText: ch });
      await cdp.send("Input.dispatchKeyEvent", { type: "keyUp", key: ch });
    }
    await page.keyboard.press("Enter");
    await expect(page.getByLabel("كمية لبن طازج 1 لتر", { exact: true })).toHaveValue("2");
    await expect(page.getByLabel("كمية خبز بلدي", { exact: true })).toHaveValue("2");
  });
});
