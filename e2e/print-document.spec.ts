import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { pdfStats } from "./pdf-stats";

// Unified printing (PR #54) on the design previews, no database: what stands on the paper of an accountant. The PDFs are Chrome's own.
const doc = (name: string, more = "") => `/design/print?doc=${name}${more}`;
const paper = async (page: Page, url: string) => {
  await page.goto(url);
  await expect(page.locator("html")).toHaveClass(/mz-print-(report|doc)/);
  await page.evaluate(() => document.fonts.ready);
  await page.emulateMedia({ media: "print" });
};
const pageRule = (page: Page) => page.evaluate(() => document.getElementById("mz-print-scope-page")?.textContent ?? "");

test.describe("a document that is not in force cannot pass as a valid one", () => {
  for (const [name, status, word] of [["invoice", "cancelled", "ملغى"], ["purchase-invoice", "draft", "مسودة"], ["supplier-payment", "cancelled", "ملغاة"], ["transfer", "cancelled", "ملغى"]] as const) {
    test(`${name}, ${status}: the word is drawn on every sheet`, async ({ page }) => {
      await paper(page, doc(name, `&status=${status}&lines=60`));
      const mark = page.locator(".mz-pd__mark");
      await expect(mark).toBeVisible();
      await expect(mark).toHaveText(word);
      // a fixed box is what Chrome repeats on each printed page
      expect(await mark.evaluate((el) => getComputedStyle(el).position)).toBe("fixed");
    });
  }
  test("the share page's own number line names the status and the document; a valid one has no mark", async ({ page }) => {
    await paper(page, doc("invoice", "&status=cancelled"));
    expect(await pageRule(page)).toContain("ملغى · INV-2026-00412");
    await paper(page, doc("invoice"));
    await expect(page.locator(".mz-pd__mark")).toHaveCount(0);
    expect(await pageRule(page)).toContain("INV-2026-00412");
  });
});

test("sixty lines: A4, the head at the top of each page, the totals and signatures with the last lines", async ({ page }) => {
  await paper(page, doc("invoice", "&lines=60"));
  const st = pdfStats(await page.pdf({ preferCSSPageSize: true }));
  expect(st.pages).toBe(3);
  for (const [w, h] of st.sizes) { expect(Math.abs(w - 595.28)).toBeLessThan(2); expect(Math.abs(h - 841.89)).toBeLessThan(2); }
  const table = page.locator(".mz-pd-table").first();
  expect(await table.locator("thead").first().evaluate((el) => getComputedStyle(el).display)).toBe("table-header-group");
  const tail = page.locator(".mz-pd-table__tail").first();
  expect(await tail.evaluate((el) => getComputedStyle(el).breakInside)).toBe("avoid");
  await expect(tail.locator(".mz-pd__totals")).toBeVisible();
  await expect(tail.locator(".mz-pd-table__no").last()).toHaveText("60");
  // an invoice's signatures stand with its payments; an entry has none, so they stand with its last lines
  await expect(page.locator(".mz-pd__close").last().getByRole("table", { name: "الدفعات", exact: true })).toBeVisible();
  await expect(page.locator(".mz-pd__close").last().locator(".mz-pd__sign")).toBeVisible();
  await paper(page, doc("journal", "&lines=60"));
  await expect(page.locator(".mz-pd-table__tail .mz-pd__sign")).toBeVisible();
});

// the app's space under a page once took a sheet of its own wherever the last line of a document ended near the foot of one
test("no sheet is blank, at the lengths that had one and around them", async ({ page }) => {
  test.setTimeout(240_000);
  const around = (n: number) => [n - 1, n, n + 1];
  const lengths = { "purchase-invoice": [4, 28, 52, 75].flatMap(around), journal: [20, 51].flatMap(around), payroll: [10, 31, 45, 58, 71].flatMap(around), count: [15, 16, 41, 42, 300] };
  for (const [name, all] of Object.entries(lengths)) {
    let before = 0;
    for (const n of all) {
      await paper(page, doc(name, `&lines=${n}`));
      const st = pdfStats(await page.pdf({ preferCSSPageSize: true }));
      expect(st.sheets.length, `${name}, ${n} lines: a stream of text for each sheet`).toBeGreaterThanOrEqual(st.pages);
      expect(Math.min(...st.sheets.slice(0, st.pages)), `${name}, ${n} lines: ${st.pages} sheets, one with its number alone`).toBeGreaterThan(100);
      expect(st.pages, `${name}, ${n} lines`).toBeGreaterThanOrEqual(before);
      before = st.pages;
    }
  }
});

test("the trial balance keeps its opening balances on paper, and its total is on the last sheet alone", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 }); // printed from a phone too
  await paper(page, "/design/trial-balance");
  await expect(page.getByRole("columnheader", { name: "أول المدة" }).first()).toBeVisible();
  expect(await page.locator("tfoot").first().evaluate((el) => getComputedStyle(el).display), "a table-footer-group is drawn again on each page").toBe("table-row-group");
  await expect(page.getByTestId("print-branch")).toBeVisible();
  // a full landscape sheet (210 mm less the margins and the head of the table) holds thirty accounts or more
  const row = await page.locator(".mz-table tbody tr").first().evaluate((el) => el.getBoundingClientRect().height);
  expect(Math.floor((178 * 96) / 25.4 / row) - 1).toBeGreaterThanOrEqual(30);
  // the paper's one form of the currency, after the amount, on the amounts the screen writes «SDG 250,000.00»
  const cur = page.getByTestId("opening-warning").locator(".mz-amount__cur");
  expect(await cur.evaluate((el) => [getComputedStyle(el, "::after").content, getComputedStyle(el).fontSize, getComputedStyle(el).order])).toEqual(['"ج.س"', "0px", "1"]);
});

test("a quote is printed to be sent: no mark on a draft; a rejected one says so on the sheet", async ({ page }) => {
  await paper(page, doc("quote", "&status=draft"));
  await expect(page.locator(".mz-pd__mark")).toHaveCount(0);
  await paper(page, doc("quote", "&status=rejected"));
  await expect(page.locator(".mz-pd__mark")).toHaveText("مرفوض");
});

test("a report's totals stand under their columns", async ({ page }) => {
  await page.setViewportSize({ width: 700, height: 900 }); // narrower than the card breakpoint, as an A4 page is
  await paper(page, doc("sales-report"));
  const x = (sel: string) => page.locator(sel).evaluateAll((els) => els.map((el) => Math.round(el.getBoundingClientRect().left)));
  expect(await x("table.mz-table tfoot tr > *")).toEqual(await x("table.mz-table thead tr > *"));
});

test("the paper of a purchase order never holds the expected price", async ({ page }) => {
  await paper(page, doc("po"));
  const sheet = page.locator(".mz-pd--paper");
  await expect(sheet).toBeVisible();
  await expect(sheet).not.toContainText("السعر المتوقع");
  await expect(sheet).not.toContainText("8,100");
});

test("a dollar invoice paid partly in pounds: each payment names its own currency", async ({ page }) => {
  await paper(page, doc("invoice-usd"));
  const paid = page.getByRole("table", { name: "الدفعات", exact: true }).locator("tbody tr");
  await expect(paid.nth(0)).toContainText("420,000");
  await expect(paid.nth(0)).toContainText("ج.س");
  await expect(paid.nth(1)).toContainText("80.00 $");
});

test("a logo that never answers does not hold the print; with nothing to wait for it opens inside the tap", async ({ page }) => {
  await page.addInitScript(() => { (window as unknown as { printed: number }).printed = 0; window.print = () => { (window as unknown as { printed: number }).printed++; }; });
  const printed = () => page.evaluate(() => (window as unknown as { printed: number }).printed);
  const button = page.getByRole("button", { name: "اطبع" });
  await page.goto(doc("po"));
  await expect(page.locator("html")).toHaveClass(/mz-print-doc/);
  await page.evaluate(() => document.fonts.ready);
  expect(await button.evaluate((el) => { (el as HTMLButtonElement).click(); return (window as unknown as { printed: number }).printed; }), "in the same task as the tap").toBe(1);

  await page.route("**/design/no-such-logo.png", () => { /* never answered */ });
  await page.goto(doc("po", "&logo=broken"), { waitUntil: "domcontentloaded" });
  await expect(page.locator("html")).toHaveClass(/mz-print-doc/);
  await button.click();
  await expect.poll(printed, { timeout: 8_000 }).toBe(1);
});

test("the head: two facing boxes of one size on paper, one across the page when there is no party, one column on a phone", async ({ page }) => {
  const boxes = () => page.locator(".mz-pd__box").evaluateAll((els) => els.map((el) => { const r = el.getBoundingClientRect(); return [r.left, r.top, r.width, r.height].map(Math.round); }));
  await page.setViewportSize({ width: 688, height: 900 }); // an A4 page without its margins
  for (const [name, facing] of [["invoice", 2], ["quote", 2], ["payslip", 2], ["statement", 2], ["purchase-invoice", 2], ["supplier-payment", 2], ["transfer", 2], ["journal", 2], ["payroll", 2], ["customer-statement", 2], ["opening", 1]] as const) {
    await paper(page, doc(name, "&long=1"));
    const b = await boxes();
    expect(b.length, name).toBe(facing);
    if (facing === 2) {
      expect([b[0][1], b[0][2], b[0][3]], `${name}: beside each other, as wide and as high`).toEqual([b[1][1], b[1][2], b[1][3]]);
      expect(b[0][0], `${name}: the document's data at the start, the right in Arabic`).toBeGreaterThan(b[1][0]);
    } else expect(b[0][2], name).toBeGreaterThan(600);
    // the labels stand in one column and the values in another; nothing leaves its box
    const [x, out] = await page.locator(".mz-pd__box").first().evaluate((el) => [new Set([...el.querySelectorAll("dt")].map((t) => Math.round(t.getBoundingClientRect().right))).size, el.scrollWidth - el.clientWidth]);
    expect(x, name).toBe(facing === 2 ? 1 : 2);
    expect(out, name).toBeLessThanOrEqual(0);
  }
  await page.emulateMedia({ media: "screen" });
  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto(doc("invoice", "&long=1"));
  const b = await boxes();
  expect(b[1][1], "the customer under the invoice's data").toBeGreaterThan(b[0][1] + b[0][3] - 1);
  // printed from the phone: two again
  await page.emulateMedia({ media: "print" });
  const p = await boxes();
  expect(p[0][1]).toBe(p[1][1]);
});

test("two values beside a pair of words are read in the order of the words, in Arabic and in English, in a numeric cell too", async ({ page, context, baseURL }) => {
  for (const [locale, dir] of [["ar", "rtl"], ["en", "ltr"]] as const) {
    await context.addCookies([{ name: "mizan_locale", value: locale, url: baseURL! }]);
    await page.goto("/design/components");
    await expect(page.locator("html")).toHaveAttribute("dir", dir);
    const pairs = page.locator(".mz-pair");
    await expect(pairs).toHaveCount(2);
    // streamed in hidden until the page's loader gives way (the first open of a fresh server): a hidden pair has no places to compare
    for (const pair of await pairs.all()) await expect(pair).toBeVisible();
    for (const media of ["screen", "print"] as const) {
      await page.emulateMedia({ media });
      for (const xs of await pairs.evaluateAll((els) => els.map((el) => [...el.querySelectorAll("bdi")].map((b) => b.getBoundingClientRect().left)))) {
        expect(xs[0] > xs[1], `${locale}, ${media}: the first value stands ${dir === "rtl" ? "right" : "left"} of the second`).toBe(dir === "rtl");
      }
    }
    await page.emulateMedia({ media: null });
  }
});

test("the shared documents fit a phone's width", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  for (const name of ["invoice", "quote", "receipt", "statement", "po-share", "payslip"]) {
    await page.goto(doc(name));
    await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
    expect(await page.evaluate(() => document.documentElement.scrollWidth), `${name} scrolls sideways`).toBeLessThanOrEqual(391);
    // the totals and signatures are read without scrolling the lines sideways
    const close = await page.locator(".mz-pd__close").last().boundingBox();
    expect(close!.x, name).toBeGreaterThanOrEqual(0);
    expect(close!.x + close!.width, name).toBeLessThanOrEqual(391);
  }
});

// Printed inside the app (/[companyId]/print), a document is the sheet of its share link with the company's logo on it
test.describe("the in-app paper and the share link's", () => {
  for (const name of ["invoice", "quote", "return", "receipt", "po-share", "payslip"]) {
    test(`${name}: the logo is on the first alone; without one the two sheets are equal, word for word and place for place`, async ({ page }) => {
      const places = () => page.locator(".mz-pd").evaluate((el) => Array.from(el.querySelectorAll("*")).map((n) => { const r = n.getBoundingClientRect(); return [n.tagName, n.children.length ? "" : n.textContent, Math.round(r.width), Math.round(r.height)].join("|"); }));
      await page.setViewportSize({ width: 688, height: 1000 }); // the width of an A4 sheet inside its margins
      await paper(page, doc(name, "&app=1"));
      await expect(page.locator(".mz-pd__logo")).toBeVisible();
      await expect(page.getByRole("button", { name: "اطبع أو احفظ PDF" })).toBeHidden();
      await expect(page.getByRole("navigation", { name: /القائمة/ })).toHaveCount(0);
      const rule = await pageRule(page);
      const st = pdfStats(await page.pdf({ preferCSSPageSize: true }));
      await paper(page, doc(name, "&app=1&logo=0"));
      await expect(page.locator(".mz-pd__logo")).toHaveCount(0);
      const bare = await places();
      await paper(page, doc(name));
      await expect(page.locator(".mz-pd__logo")).toHaveCount(0);
      expect(bare).toEqual(await places());
      expect(rule).toBe(await pageRule(page)); // A4, the number and the status beside the page number
      expect(st.pages).toBe(pdfStats(await page.pdf({ preferCSSPageSize: true })).pages);
    });
  }
  test("sixty lines and a logo: no blank sheet; printed from a phone too", async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await paper(page, doc("invoice", "&app=1&lines=60"));
    const st = pdfStats(await page.pdf({ preferCSSPageSize: true }));
    expect(st.pages).toBe(3);
    expect(Math.min(...st.sheets.slice(0, st.pages))).toBeGreaterThan(100);
  });
  test("a logo whose file is gone does not hold the print", async ({ page }) => {
    await page.addInitScript(() => { (window as unknown as { printed: number }).printed = 0; window.print = () => { (window as unknown as { printed: number }).printed++; }; });
    await page.route("**/design/no-such-logo.png", () => { /* never answered */ });
    await page.goto(doc("invoice", "&app=1&logo=broken"), { waitUntil: "domcontentloaded" });
    await expect(page.locator("html")).toHaveClass(/mz-print-report/);
    await page.getByRole("button", { name: "اطبع أو احفظ PDF" }).click();
    await expect.poll(() => page.evaluate(() => (window as unknown as { printed: number }).printed), { timeout: 8_000 }).toBe(1);
  });
});

// Ctrl+P the moment a page shows: none of its JavaScript files has come (they are cut off here), so nothing has put the print class on <html>
test("before the page's own code runs, no notice, menu, trail or button of the app is on any paper", async ({ page }) => {
  test.setTimeout(180_000);
  await page.route("**/_next/static/**/*.js*", (r) => r.abort());
  const documents = ["po", "purchase-invoice", "purchase-return", "supplier-payment", "journal", "payroll", "issue-voucher", "receipt-voucher", "transfer", "count", "write-off", "opening",
    ...["invoice", "quote", "return", "receipt", "po-share", "payslip"].map((d) => `${d}&app=1`)];
  for (const name of [...documents, "customer-statement", "sales-report"]) {
    await page.emulateMedia({ media: "screen" });
    await page.goto(doc(name), { waitUntil: "domcontentloaded" });
    await expect(page.locator(".mz-main .mz-banner").first(), `${name}: the shell's notices are on the screen`).toBeVisible();
    await expect(page.locator("html")).not.toHaveClass(/mz-print/);
    await page.emulateMedia({ media: "print" });
    await expect(page.locator(".mz-pd, .mz-pd-report").first(), name).toBeVisible();
    // every visible text outside the paper's own document; a report's table is the page's, so there only the shell's parts are looked for
    const stray = await page.locator("body").evaluate((body, whole) => Array.from(body.querySelectorAll<HTMLElement>("*"))
      .filter((el) => el.checkVisibility({ visibilityProperty: true }) && el.getClientRects().length > 0)
      .filter((el) => (whole ? !el.closest(".mz-pd") && Array.from(el.childNodes).some((n) => n.nodeType === 3 && n.textContent!.trim() !== "")
        : el.matches("button, nav, aside, select, .mz-banner, .mz-trail, .mz-skip, .mz-mobilebar, .mz-sidebar, dialog")))
      .map((el) => `${el.tagName}.${el.className}: ${el.textContent!.trim().slice(0, 60)}`), documents.includes(name));
    expect(stray, name).toEqual([]);
  }
});

test("the shell's open alerts panel does not lie over the paper", async ({ page }) => {
  await page.goto(doc("invoice", "&app=1"));
  await expect(page.locator("html")).toHaveClass(/mz-print-report/);
  await page.getByRole("button", { name: /التنبيهات/ }).filter({ visible: true }).first().click();
  const panel = page.getByRole("dialog", { name: "التنبيهات" });
  await expect(panel).toBeVisible();
  await page.emulateMedia({ media: "print" });
  await expect(page.locator("dialog[open]")).toBeHidden();
  await expect(page.locator(".mz-pd")).toBeVisible();
});

test("a long address of the customer wraps inside his box, on the link and in the app, on A4 and on a phone", async ({ page }) => {
  for (const width of [688, 390]) {
    await page.setViewportSize({ width, height: 1000 });
    for (const name of ["invoice", "quote"]) {
      for (const where of ["", "&app=1"]) {
        for (const media of ["print", "screen"] as const) {
          await page.emulateMedia({ media: "screen" });
          await page.goto(doc(name, `&long=1${where}`));
          const value = page.locator(".mz-pd__rows dd").filter({ hasText: "مربعمربع" });
          await expect(value).toBeVisible();
          await page.emulateMedia({ media });
          const fit = await value.evaluate((dd) => {
            const box = dd.closest(".mz-pd__box")!.getBoundingClientRect(), text = dd.querySelector("bdi")!.getBoundingClientRect(), line = parseFloat(getComputedStyle(dd).lineHeight);
            return { inside: text.left >= box.left - 0.5 && text.right <= box.right + 0.5 && text.bottom <= box.bottom + 0.5, lines: Math.round(text.height / line), page: document.documentElement.scrollWidth <= window.innerWidth };
          });
          expect(fit, `${name}${where} ${width} ${media}`).toMatchObject({ inside: true, page: true });
          expect(fit.lines).toBeGreaterThan(2);
        }
      }
    }
  }
});

for (const locale of ["ar", "en"]) {
  test(`T009: the note beside a purchase order's weight and volume is no larger than the figures (${locale})`, async ({ page, context, baseURL }) => {
    await context.addCookies([{ name: "mizan_locale", value: locale, url: baseURL! }]);
    await paper(page, doc("po"));
    const note = page.locator(".mz-pd__beside");
    await expect(note).toHaveText(locale === "ar" ? "(بلا الأصناف التي لم يُسجَّل لها)" : "(without the items that have none on file)"); // the volume: one item has none
    const [small, figure] = await note.evaluate((el) => [el, el.closest("dd")!].map((e) => parseFloat(getComputedStyle(e).fontSize)));
    expect(small).toBeLessThan(figure);
  });
}
