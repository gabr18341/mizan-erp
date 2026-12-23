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

  // fix/till-scroll (owner's report, 2026-12-17): on a laptop window the cart pane ran below the window under the status bar and the wheel
  // could not reach the drawer. The pane now ends at the window's foot and scrolls on its own.
  for (const vp of [{ width: 1280, height: 640 }, { width: 1366, height: 768 }, { width: 1024, height: 768 }]) {
    test(`${vp.width}×${vp.height}: the cart pane scrolls with the wheel to the drawer, whose buttons work`, async ({ page }) => {
      await page.setViewportSize(vp);
      await open(page);
      await expect(lines(page)).toHaveCount(5); // the sample cart: several lines
      const pane = page.locator(".mz-pos__side");
      const m = await pane.evaluate((el) => ({
        bottom: el.getBoundingClientRect().bottom, sh: el.scrollHeight, ch: el.clientHeight, oy: getComputedStyle(el).overflowY,
        pageOverflow: document.scrollingElement!.scrollHeight - innerHeight,
      }));
      expect(m.bottom).toBeLessThanOrEqual(vp.height + 0.5); // nothing of the pane below the window
      expect(m.pageOverflow).toBeLessThanOrEqual(0); // and nothing to scroll the page to
      if (m.sh > m.ch) expect(["auto", "scroll"]).toContain(m.oy); // what overflows can be scrolled

      const cashOut = pane.getByRole("button", { name: "سحب", exact: true });
      const hint = pane.getByText("إقفال الوردية من");
      const inView = (l: typeof cashOut) => l.evaluate((el) => { const r = el.getBoundingClientRect(); return r.top >= 0 && r.bottom <= innerHeight; });
      const box = (await pane.boundingBox())!;
      await page.mouse.move(box.x + box.width / 2, box.y + box.height - 40);
      await expect.poll(async () => { await page.mouse.wheel(0, 200); return (await inView(cashOut)) && (await inView(hint)); }).toBe(true);
      await cashOut.click({ trial: true }); // nothing covers it
      await cashOut.click();
      await expect(page.getByRole("dialog", { name: "سحب من الدرج" })).toBeVisible();
    });
  }

  test("a phone: no page-wide sideways scroll, the bottom bar carries the total, a tap on a card does not scroll the page", async ({ page }) => {
    await page.setViewportSize({ width: 375, height: 812 });
    await open(page);
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(375);
    const toCart = page.getByRole("button", { name: "الفاتورة", exact: true });
    await expect(toCart).toBeVisible();
    await page.evaluate(() => window.scrollTo(0, 0));
    // a card in view above the bottom bar (pos-compact-cart: the first row is no longer under the search, so the rows sit lower; a card
    // under the fixed bar would make Playwright scroll the page to reach it, which is not what this checks)
    await card(page, /جبنة بيضاء/).click();
    await expect(page.getByLabel("كمية جبنة بيضاء 500 جم", { exact: true })).toHaveValue("1");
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

// feat/pos-cashier-ux (owner-approved, 2026-12-17): the pay dialog, the last sale, the discount limit, held carts, the drawer and the
// open-shift prefill, on the preview's sample data (its own IndexedDB database; a sale stays in its outbox). window.print is recorded.
test.describe("the cashier screen (pos-cashier-ux)", () => {
  test.beforeEach(async ({ page }) => {
    await page.addInitScript(() => { window.print = () => {}; });
  });

  test("H2: «الدفع» stops on a line without its price, with its field focused and the note under the total", async ({ page }) => {
    await open(page); // the sample cart has a top-up whose price is typed (the sample cashier holds pos.price.override)
    await expect(page.getByText("ينقصه سعر صنف")).toBeVisible();
    await page.keyboard.press("F12");
    await expect(page.getByRole("dialog")).toHaveCount(0);
    await expect(page.getByText(/^اكتب سعر «.+» في سطره قبل الدفع\.$/)).toBeVisible();
    await expect(page.getByLabel(/^سعر /)).toBeFocused();
  });

  test("F12 then Enter sells at the exact total; the last sale replaces the total with reprint and WhatsApp", async ({ page }) => {
    await open(page, "?empty=1");
    await card(page, /خبز بلدي/).click();
    await page.keyboard.press("F12");
    const pay = page.getByRole("dialog", { name: /^الدفع — 150\.00 ج\.س$/ });
    await expect(pay.getByLabel("المبلغ المستلم")).toBeFocused();
    // H1: one «إلغاء» (the footer's), not a second one in the header
    await expect(pay.getByRole("button", { name: "إلغاء" })).toHaveCount(1);
    await page.keyboard.press("Enter");
    await expect(pay).toHaveCount(0);
    const sold = page.getByTestId("pos-last-sale");
    await expect(sold).toContainText("تم البيع");
    await expect(sold).toContainText(/فاتورة .+-\d{6}/);
    await expect(total(page)).toHaveCount(0);
    await expect(sold.getByRole("button", { name: "أعد الطباعة" })).toBeVisible();
    await expect(sold.getByRole("link", { name: "واتساب" })).toHaveAttribute("href", /^https:\/\/wa\.me\/\?text=.*%2Fshare%2F/);
    // the next item brings the amount due back
    await card(page, /خبز بلدي/).click();
    await expect(sold).toHaveCount(0);
    await expect(total(page)).toContainText("150.00");
  });

  test("H4/H6: Bankak fills what is owed and requires its number; dollars show the rate and the change before the sale", async ({ page }) => {
    await open(page, "?empty=1");
    await card(page, /خبز بلدي/).click(); // 150
    await page.keyboard.press("F12");
    const pay = page.getByRole("dialog", { name: /^الدفع/ });
    await pay.getByLabel("المبلغ المستلم").fill("50");
    await expect(pay.getByTestId("pos-pay-preview")).toContainText("المتبقي");
    await expect(pay.getByTestId("pos-pay-preview")).toContainText("100.00");
    await pay.getByRole("button", { name: "بنكك" }).click();
    await expect(pay.getByLabel("بنكك", { exact: true })).toHaveValue("100.00");
    await expect(pay.getByLabel("رقم عملية بنكك")).toBeFocused();
    await pay.getByRole("button", { name: "أكمل البيع" }).click();
    await expect(pay.getByText("اكتب رقم عملية بنكك.")).toBeVisible();
    await expect(pay).toBeVisible();
    // dollars instead: 1 $ = 3,000; $1 against 150 → 2,850 back (step 50)
    await pay.getByLabel("بنكك", { exact: true }).fill("");
    await pay.getByLabel("المبلغ المستلم").fill("");
    await pay.getByRole("button", { name: "دولار" }).click();
    await expect(pay.getByText(/1 \$ = 3,000\.00 ج\.س/)).toBeVisible();
    await pay.getByLabel("دولار نقداً (USD)").fill("1");
    await expect(pay.getByTestId("pos-pay-preview")).toContainText("رجّع للزبون");
    await expect(pay.getByTestId("pos-pay-preview")).toContainText("2,850.00");
    await pay.getByRole("button", { name: "أكمل البيع" }).click();
    const sold = page.getByTestId("pos-last-sale");
    await expect(sold).toContainText("رجّع للزبون");
    await expect(sold).toContainText("2,850.00");
  });

  test("M2: the discount names the cashier's limit; above it with no supervisor PIN on the device it says how to fix it", async ({ page }) => {
    await open(page, "?empty=1");
    await card(page, /خبز بلدي/).click();
    await page.keyboard.press("F4");
    const dlg = page.getByRole("dialog", { name: "خصم على الفاتورة كلها" });
    await expect(dlg.getByLabel("نسبة الخصم %")).toBeFocused();
    await expect(dlg.getByText("حدّك 10% — أكثر يحتاج رمز مشرف.")).toBeVisible();
    await dlg.getByLabel("نسبة الخصم %").fill("20");
    await dlg.getByRole("button", { name: "طبّق الخصم" }).click();
    await expect(dlg.getByText(/رمز نقطة البيع الخاص بي/)).toBeVisible();
    await dlg.getByLabel("نسبة الخصم %").fill("10");
    await dlg.getByRole("button", { name: "طبّق الخصم" }).click();
    await expect(dlg).toHaveCount(0);
    await expect(total(page)).toContainText("135.00"); // 10 % off 150
  });

  test("T009: pictures with a placeholder where the device has none; the sale unit; not for sale; the lowest price and a supervisor's PIN", async ({ page }) => {
    await open(page, "?empty=1&fields=1");
    const pic = (name: RegExp) => card(page, name).getByTestId("pos-card-picture");
    await expect(pic(/أرز بسمتي/)).toHaveAttribute("data-state", "image");
    for (const name of [/شاي الغزالتين/, /خبز بلدي/]) await expect(pic(name)).toHaveAttribute("data-state", "none");
    await expect(card(page, /صابون غسيل/)).toHaveCount(0);
    const scan = page.getByLabel(SCAN);
    await scan.fill("6251000000073");
    await scan.press("Enter");
    await expect(page.getByText(/«صابون غسيل» معلَّم «ليس للبيع»/)).toBeVisible();
    await expect(lines(page)).toHaveCount(0);
    await scan.fill("");
    await card(page, /زيت فول سوداني/).click();
    await expect(lines(page).first()).toContainText("75,000.00"); // the carton
    await page.keyboard.press("F8");
    await card(page, /أرز بسمتي/).click();
    await page.keyboard.press("F4");
    const dlg = page.getByRole("dialog", { name: "خصم على الفاتورة كلها" });
    await dlg.getByLabel("نسبة الخصم %").fill("10");
    await dlg.getByRole("button", { name: "طبّق الخصم" }).click();
    await expect(page.getByTestId("pos-line-warn")).toHaveText(/أقل من أدنى سعر بيع: 4,300\.00/);
    await page.keyboard.press("F12");
    await expect(page.getByRole("dialog", { name: /^الدفع — 4,050\.00/ }).getByLabel("المبلغ المستلم")).toBeFocused();
    await page.keyboard.press("Enter");
    const ask = page.getByRole("dialog", { name: "موافقة المشرف على البيع بأقل من أدنى سعر" });
    await expect(ask).toContainText("بـ4,050.00، وأدنى سعر له 4,300.00");
    await ask.getByLabel("رمز نقطة البيع").fill("4321");
    await ask.getByRole("button", { name: "وافق" }).click();
    await expect(page.getByTestId("pos-last-sale")).toBeVisible();
    await expect(page.getByText(/سيراجعه المدير بعد الرفع: البيع بأقل من أدنى سعر/)).toBeVisible();
  });

  test("M3/M4: held invoices say when, how much and for whom; the drawer opens in its mode with the only account chosen", async ({ page }) => {
    await open(page, "?empty=1");
    await card(page, /خبز بلدي/).click();
    await page.keyboard.press("F8");
    const row = page.getByRole("button", { name: /^استرجع فاتورة \d\d:\d\d · صنف واحد · 150\.00$/ });
    await expect(row).toBeVisible();
    await card(page, /سكر كنانة/).click();
    await row.click();
    await expect(page.getByText(/^عُلّقت الفاتورة الحالية واسترجعت فاتورة \d\d:\d\d\.$/)).toBeVisible();
    await expect(page.getByLabel("كمية خبز بلدي", { exact: true })).toHaveValue("1");

    await page.getByRole("button", { name: "سحب", exact: true }).click();
    const cash = page.getByRole("dialog", { name: "سحب من الدرج" });
    await expect(cash.getByLabel("المبلغ", { exact: true })).toBeFocused();
    await expect(cash.getByRole("button", { name: "مصروفات نثرية" })).toHaveAttribute("aria-pressed", "true");
    await cash.getByLabel("المبلغ", { exact: true }).fill("500");
    await cash.getByRole("button", { name: "سجّل السحب" }).click();
    await expect(page.getByText("سُجّلت حركة الدرج.")).toBeVisible();
  });

  test("M5/M6: the shift closes from the hand-over; the next one starts from the count, and Escape does not hand over", async ({ page }) => {
    await open(page, "?empty=1");
    await expect(page.getByRole("button", { name: "إقفال الوردية" })).toHaveCount(0);
    await page.getByRole("button", { name: "سلّم الوردية / خروج" }).click();
    const dlg = page.getByRole("dialog", { name: "تسليم الوردية والخروج" });
    await dlg.getByRole("button", { name: "أقفل الوردية" }).click();
    const close = page.getByRole("dialog", { name: "إقفال الوردية" });
    await expect(close.getByLabel("النقدية المعدودة في الدرج")).toBeFocused();
    await close.getByLabel("النقدية المعدودة في الدرج").fill("18500");
    await close.getByRole("button", { name: "أقفل الوردية" }).click();
    await page.getByRole("dialog", { name: "تقرير إقفال الوردية (Z)" }).getByRole("button", { name: "تم" }).last().click();
    await dlg.getByRole("button", { name: "ارجع إلى البيع" }).first().click();
    const reopen = page.getByRole("dialog", { name: "فتح وردية" });
    const opening = reopen.getByLabel("النقدية الافتتاحية في الدرج");
    await expect(opening).toHaveValue("18500.00");
    await expect(reopen.getByText("آخر إقفال لهذا الجهاز: 18,500.00. اكتب المعدود إن اختلف.")).toBeVisible();
    await expect(opening).toBeFocused();
    await page.keyboard.press("Escape");
    await expect(reopen).toBeVisible();
    await expect(page.getByRole("dialog", { name: "تسليم الوردية والخروج" })).toHaveCount(0);
    await page.keyboard.type("20000"); // the count was selected: typing replaces it
    await expect(opening).toHaveValue("20000");
  });

  test("the till links back to the company dashboard, in a new tab", async ({ page }) => {
    await open(page, "?empty=1");
    const link = page.getByTestId("pos-dashboard");
    await expect(link).toHaveText("العودة إلى لوحة الشركة");
    await expect(link).toHaveAttribute("href", /^\/[0-9a-f-]{36}$/);
    await expect(link).toHaveAttribute("target", "_blank");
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
