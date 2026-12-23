import { mkdirSync } from "node:fs";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated, hydrated } from "./hydration";

// The document date of stock documents (owner decision O32): vouchers, write-offs, transfers (send date) and the receipt (receive date),
// from their /design previews: real components, fabricated data, no database. Screenshots go to DOC_DATE_SHOTS_DIR when set (never
// committed), else to Playwright's output dir.
const P = "/design/inventory/stock";
const DIR = process.env.DOC_DATE_SHOTS_DIR ?? "test-results/document-date";
const SIZES = { desktop: { width: 1280, height: 800 }, mobile: { width: 390, height: 844 } } as const;
const noSideScroll = (page: Page) => page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth);
/** the company's today as the field shows it (dd/mm/yyyy, Khartoum's calendar) */
const today = () => {
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-GB", { timeZone: "Africa/Khartoum", year: "numeric", month: "2-digit", day: "2-digit" }).formatToParts(new Date()).map((x) => [x.type, x.value]));
  return `${p.day}/${p.month}/${p.year}`;
};
const PAST_HINT = "يُسجَّل المستند بهذا التاريخ السابق، أما الرصيد والقيمة فيُحسبان على وضع اليوم لا على وضع ذلك التاريخ.";
const CLOSED_26 = "الفترة المحاسبية لتاريخ 26/11/2026 مقفلة — غيّر التاريخ إلى فترة مفتوحة، أو يعيد المالك فتح الفترة";

/** the date field once the page is hydrated and it has filled itself with today (typing earlier would be overwritten by that fill) */
async function dateField(page: Page, label: string) {
  const field = page.getByLabel(label, { exact: true });
  await hydrated(field);
  await expect(field).toHaveValue(today());
  return field;
}

test.describe("the date field of the editors: today by default, no day after today, a hint for a past day", () => {
  const EDITORS: [string, string, string][] = [
    ["issue voucher", `${P}/issue-voucher-new?filled=1`, "تاريخ الإذن"],
    ["receipt voucher", `${P}/receipt-voucher-new?filled=1`, "تاريخ الإذن"],
    ["write-off", `${P}/write-off-new`, "تاريخ الإتلاف"],
    ["transfer (send date)", `${P}/transfer-new`, "تاريخ الإرسال"],
  ];
  for (const [name, url, label] of EDITORS) {
    test(`${name}: starts on today with no hint; a past day shows the hint; a future day is refused on the field`, async ({ page }) => {
      await page.goto(url);
      const field = await dateField(page, label);
      await expect(page.getByText(PAST_HINT)).toHaveCount(0);
      await field.fill("26/11/2026");
      await expect(field).toHaveValue("26/11/2026");
      await expect(page.getByText(PAST_HINT)).toBeVisible();
      await field.fill("01/01/2099");
      await field.blur();
      await expect(page.getByText(/التاريخ لا يكون بعد /)).toBeVisible();
      await expect(page.getByText(PAST_HINT)).toHaveCount(0);
      // back to today: the hint is gone and nothing is refused
      await field.fill(today());
      await field.blur();
      await expect(page.getByText(/التاريخ لا يكون بعد /)).toHaveCount(0);
      await expect(page.getByText(PAST_HINT)).toHaveCount(0);
    });
  }

  test("an unfinished date is refused on the field when the form is submitted, and nothing is sent", async ({ page }) => {
    const posts: string[] = [];
    page.on("request", (r) => { if (r.method() === "POST") posts.push(r.url()); });
    await page.goto(`${P}/issue-voucher-new?filled=1`);
    const field = await dateField(page, "تاريخ الإذن");
    await field.fill("26/11");
    await page.getByRole("button", { name: "احفظ المسودة" }).click();
    await expect(page.getByText("اكتب التاريخ هكذا: يوم/شهر/سنة، مثل 31/12/2026")).toBeVisible();
    expect(posts).toEqual([]);
  });

  test("a stored past date comes back in the field with its hint, and the document header names it", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-draft?dated=1`);
    await expect(page.getByLabel("تاريخ الإذن", { exact: true })).toHaveValue("26/11/2026");
    await expect(page.getByText(PAST_HINT)).toBeVisible();
    const header = page.locator("main").first();
    await expect(header).toContainText("تاريخ الإذن");
    await expect(header).toContainText("26/11/2026");
    await page.goto(`${P}/transfer-draft?dated=1`);
    await expect(page.getByLabel("تاريخ الإرسال", { exact: true })).toHaveValue("26/11/2026");
    await page.goto(`${P}/write-off-draft?dated=1`);
    await expect(page.getByLabel("تاريخ الإتلاف", { exact: true })).toHaveValue("26/11/2026");
  });

  test("a draft without a date says it takes the day it is posted, and shows today in the field", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-draft`);
    await expect(page.locator("main").first()).toContainText("يوم الترحيل");
    await dateField(page, "تاريخ الإذن");
  });

  test("counts and opening stock have no document date", async ({ page }) => {
    await page.goto(`${P}/count-new`);
    await expect(page.getByRole("heading", { level: 1 }).first()).toBeVisible();
    await expect(page.getByLabel(/تاريخ المستند|تاريخ الإذن|تاريخ الإتلاف|تاريخ الإرسال/)).toHaveCount(0);
  });
});

test.describe("the receive dialog: its own date, never before the send", () => {
  test("starts on today; the hint names the send date; a past day shows the past-date hint", async ({ page }) => {
    await page.goto(`${P}/transfer-receive`);
    const field = await dateField(page, "تاريخ الاستلام");
    await expect(page.getByText("لا يسبق تاريخ الإرسال (01/12/2026).")).toBeVisible();
    await field.fill("02/12/2026");
    await expect(page.getByText(PAST_HINT)).toBeVisible();
  });

  test("a day before the send is refused on the field before anything is sent", async ({ page }) => {
    const posts: string[] = [];
    page.on("request", (r) => { if (r.method() === "POST") posts.push(r.url()); });
    await page.goto(`${P}/transfer-receive`);
    const field = await dateField(page, "تاريخ الاستلام");
    await field.fill("30/11/2026");
    await field.blur();
    await expect(page.getByText("التاريخ لا يكون قبل 01/12/2026")).toBeVisible();
    await clickHydrated(page.getByRole("button", { name: "كل السطور وصلت كاملة" }));
    await page.getByRole("button", { name: "استلم التحويل" }).click();
    await expect(page.getByText("التاريخ لا يكون قبل 01/12/2026")).toBeVisible();
    expect(posts).toEqual([]);
  });

  async function submitReceipt(page: Page, url: string) {
    await page.goto(url);
    await dateField(page, "تاريخ الاستلام").catch(() => undefined);
    await clickHydrated(page.getByRole("button", { name: "كل السطور وصلت كاملة" }));
    await page.getByRole("button", { name: "استلم التحويل" }).click();
  }

  test("the database's «closed period» names the date on the date field, once", async ({ page }) => {
    await submitReceipt(page, `${P}/transfer-receive?refused=period`);
    await expect(page.getByText(CLOSED_26)).toHaveCount(1);
    const text = await page.locator("main").innerText();
    expect(text).not.toMatch(/PERIOD_CLOSED|doc_date/);
  });

  test("the database's «before the send» is said on the date field in plain Arabic", async ({ page }) => {
    await submitReceipt(page, `${P}/transfer-receive?refused=beforeSend`);
    await expect(page.getByText("تاريخ الاستلام قبل تاريخ الإرسال — اختر يوم الإرسال أو ما بعده")).toHaveCount(1);
    const text = await page.locator("main").innerText();
    expect(text).not.toMatch(/before_send|doc_date|VALIDATION_FAILED/);
  });
});

test.describe("the date refusals of saving and posting, in plain Arabic", () => {
  for (const [name, url, label] of [
    ["voucher", `${P}/issue-voucher-new?error=date`, "تاريخ الإذن"],
    ["write-off", `${P}/write-off-new?error=date`, "تاريخ الإتلاف"],
    ["transfer", `${P}/transfer-new?error=date`, "تاريخ الإرسال"],
  ] as const) {
    test(`${name}: «a future date» is on the date field`, async ({ page }) => {
      await page.goto(url);
      await expect(page.getByLabel(label, { exact: true })).toBeVisible();
      await expect(page.getByText("لا يُقبل تاريخ في المستقبل — اختر اليوم أو يوماً سابقاً").first()).toBeVisible();
      expect(await page.locator("main").innerText()).not.toMatch(/doc_date|future|VALIDATION_FAILED/);
    });
  }

  test("posting a voucher into a closed period: the dialog names the date and says who can open it", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-draft?dated=1&error=period`);
    const dialog = page.getByRole("dialog");
    await expect(dialog).toContainText("فترة 26/11/2026 مقفلة، فلا يُرحَّل الإذن بهذا التاريخ");
    await expect(dialog).toContainText("غيّر تاريخ الإذن في المسودة إلى فترة مفتوحة ثم رحّله، أو يعيد المالك فتح الفترة");
    await expect(dialog).not.toContainText("PERIOD_CLOSED");
  });

  test("sending a transfer into a closed period: the dialog names the date", async ({ page }) => {
    await page.goto(`${P}/transfer-draft?dated=1&sendFail=period`);
    await clickHydrated(page.getByRole("button", { name: "أرسل التحويل" }));
    await page.getByRole("dialog").getByRole("button", { name: "أرسل التحويل" }).click();
    await expect(page.getByRole("dialog")).toContainText(CLOSED_26);
  });
});

test.describe("lists show the document date, with when it was made beside it", () => {
  test("vouchers: the voucher date column; a draft without a date shows a dash", async ({ page }) => {
    await page.goto(`${P}/issue-vouchers`);
    await expect(page.getByRole("columnheader", { name: "تاريخ الإذن" })).toBeVisible();
    await expect(page.getByTestId("voucher-date-ISS-MAIN-0002")).toHaveText("26/11/2026");
    await expect(page.getByTestId("voucher-date-ISS-MAIN-0003")).toHaveText("—");
    // the real moments stay: made 28/11, posted 28/11 (the voucher is dated two days before)
    await expect(page.getByRole("row", { name: /ISS-MAIN-0002/ })).toContainText("28/11/2026");
  });
  test("transfers: the send date and the creation day", async ({ page }) => {
    await page.goto(`${P}/transfers?tab=all`);
    await expect(page.getByRole("columnheader", { name: "تاريخ الإرسال" })).toBeVisible();
    await expect(page.getByRole("columnheader", { name: "تاريخ الإنشاء" })).toBeVisible();
    await expect(page.getByTestId("transfer-date-TRF-MAIN-14")).toHaveText("01/12/2026");
    await expect(page.getByTestId("transfer-date-TRF-MAIN-13")).toHaveText("—");
  });
  test("write-offs: the document date and the creation day", async ({ page }) => {
    await page.goto(`${P}/write-offs?tab=all`);
    await expect(page.getByRole("columnheader", { name: "تاريخ المستند" })).toBeVisible();
    await expect(page.getByTestId("writeoff-date-ADJ-MAIN-8")).toHaveText("26/11/2026");
    await expect(page.getByTestId("writeoff-date-ADJ-MAIN-9")).toHaveText("—");
  });
  test("a posted voucher, a received transfer and a write-off name their dates in the header (they print with the document)", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-posted`);
    await expect(page.locator("main").first()).toContainText("تاريخ الإذن");
    await expect(page.locator("main").first()).toContainText("26/11/2026");
    await page.goto(`${P}/transfer-received`);
    await expect(page.locator("main").first()).toContainText("تاريخ الإرسال");
    await expect(page.locator("main").first()).toContainText("تاريخ الاستلام");
    await expect(page.locator("main").first()).toContainText("01/12/2026");
    await page.goto(`${P}/write-off-posted`);
    await expect(page.locator("main").first()).toContainText("تاريخ المستند");
    await expect(page.locator("main").first()).toContainText("26/11/2026");
  });
});

const COUNT_SENTENCE = (item: string) => new RegExp(`«${item}»: جُرد في هذا المخزن بالجرد CNT-MAIN-000007 بتاريخ 01/12/2026، فلا يُقبل مستند بهذا التاريخ أو قبله — اختر 02/12/2026 أو ما بعده`);

test.describe("the company's day comes from the server, never from the device's clock", () => {
  for (const [name, shift] of [["a phone one day ahead", 1], ["a phone one day behind", -1]] as const) {
    test(`${name}: the field still fills itself with the company's day and refuses the day after it`, async ({ page }) => {
      await page.clock.setFixedTime(new Date(Date.now() + shift * 86_400_000));
      await page.goto(`${P}/issue-voucher-new?filled=1`);
      const field = await dateField(page, "تاريخ الإذن");
      // a day after the COMPANY's today is refused with the company's day named, whatever the phone thinks
      await field.fill("01/01/2099");
      await field.blur();
      await expect(page.getByText(`التاريخ لا يكون بعد ${today()}`)).toBeVisible();
    });
  }
});

test.describe("a refusal of the date stays only while the date is the one refused", () => {
  for (const [name, url, label] of [
    ["voucher", `${P}/issue-voucher-new?error=date`, "تاريخ الإذن"],
    ["write-off", `${P}/write-off-new?error=date`, "تاريخ الإتلاف"],
    ["transfer", `${P}/transfer-new?error=date`, "تاريخ الإرسال"],
  ] as const) {
    test(`${name}: changing the date removes the old sentence`, async ({ page }) => {
      await page.goto(url);
      const sentence = page.getByText("لا يُقبل تاريخ في المستقبل — اختر اليوم أو يوماً سابقاً");
      await expect(sentence.first()).toBeVisible();
      const field = page.getByLabel(label, { exact: true });
      await hydrated(field);
      await field.fill("26/11/2026");
      await expect(sentence).toHaveCount(0);
    });
  }
});

test.describe("a date that clashes with a posted count or an opening balance (O33): said on the date, naming the item, the count and the first allowed day", () => {
  test("voucher post: the dialog says it, the open editor's date field says it too, and changing the date clears the field", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-draft?dated=1&error=count`);
    const dialog = page.getByRole("dialog");
    await expect(dialog).toContainText("CNT-MAIN-000007");
    await expect(dialog.getByText(COUNT_SENTENCE("سكر الأمل 1 كيلو"))).toBeVisible();
    expect(await page.locator("body").innerText()).not.toMatch(/before_count|doc_date|VALIDATION_FAILED|voucher\.internal/);
    // the editor behind marks its date field with the same sentence
    await expect(page.getByText(COUNT_SENTENCE("سكر الأمل 1 كيلو"))).toHaveCount(2);
    await dialog.getByRole("button", { name: "عُد" }).first().click();
    const field = page.getByLabel("تاريخ الإذن", { exact: true });
    await hydrated(field);
    await field.fill("02/12/2026");
    // the field's own copy is gone; what stays is the actions' banner, which belongs to the stored draft until it is saved again
    await expect(page.getByText(COUNT_SENTENCE("سكر الأمل 1 كيلو")).filter({ visible: true })).toHaveCount(1);
    await expect(page.getByRole("button", { name: "رحّل إذن الصرف" })).toBeDisabled();
  });
  test("voucher post: before the item's opening balance names the opening date", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-draft?dated=1&error=opening`);
    await expect(page.getByRole("dialog")).toContainText("رصيده الافتتاحي في هذا المخزن بتاريخ 01/01/2026");
    await expect(page.getByRole("dialog")).toContainText("لبن بودرة");
  });
  test("a date before the company's first fiscal year is refused on the field", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-new?error=nofiscal`);
    await expect(page.getByText("لا توجد سنة مالية لهذا التاريخ — اختر تاريخاً أحدث").first()).toBeVisible();
  });
  test("transfer send: the dialog and the editor's date field", async ({ page }) => {
    await page.goto(`${P}/transfer-draft?dated=1&sendFail=count`);
    await clickHydrated(page.getByRole("button", { name: "أرسل التحويل" }));
    await page.getByRole("dialog").getByRole("button", { name: "أرسل التحويل" }).click();
    await expect(page.getByRole("dialog")).toContainText("CNT-MAIN-000007");
    await expect(page.getByRole("dialog")).toContainText("02/12/2026");
    await expect(page.getByText(/CNT-MAIN-000007/)).toHaveCount(2);
  });
  test("write-off post: the dialog and the editor's date field", async ({ page }) => {
    await page.goto(`${P}/write-off-draft?dated=1&postFail=count`);
    await clickHydrated(page.getByRole("button", { name: "نفّذ الإتلاف" }));
    await page.getByRole("dialog").getByRole("button", { name: "نفّذ الإتلاف" }).click();
    await expect(page.getByRole("dialog")).toContainText("CNT-MAIN-000007");
    await expect(page.getByText(/CNT-MAIN-000007/)).toHaveCount(2);
  });
  test("receive: said once, on the receive date field", async ({ page }) => {
    await page.goto(`${P}/transfer-receive?refused=count`);
    await dateField(page, "تاريخ الاستلام").catch(() => undefined);
    await clickHydrated(page.getByRole("button", { name: "كل السطور وصلت كاملة" }));
    await page.getByRole("button", { name: "استلم التحويل" }).click();
    await expect(page.getByText(/CNT-MAIN-000007/)).toHaveCount(1);
    await expect(page.getByText(/02\/12\/2026 أو ما بعده/)).toBeVisible();
  });
});

test.describe("the first allowed day is never after the company's day (I-A)", () => {
  test("a count posted today: the sentence says to date the document today, with today's date", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-draft?dated=1&error=countToday`);
    await expect(page.getByRole("dialog")).toContainText("أرّخ المستند باليوم");
    await expect(page.getByRole("dialog")).toContainText(today());
    await expect(page.getByRole("dialog")).not.toContainText("أو ما بعده");
  });
  test("transfer send, the count posted today: same", async ({ page }) => {
    await page.goto(`${P}/transfer-draft?dated=1&sendFail=countToday`);
    await clickHydrated(page.getByRole("button", { name: "أرسل التحويل" }));
    await page.getByRole("dialog").getByRole("button", { name: "أرسل التحويل" }).click();
    await expect(page.getByRole("dialog")).toContainText("أرّخ المستند باليوم");
  });
  test("receive, the count posted today: same, on the receive date field", async ({ page }) => {
    await page.goto(`${P}/transfer-receive?refused=countToday`);
    await clickHydrated(page.getByRole("button", { name: "كل السطور وصلت كاملة" }));
    await page.getByRole("button", { name: "استلم التحويل" }).click();
    await expect(page.getByText(/أرّخ المستند باليوم/)).toHaveCount(1);
  });
});

test.describe("an auto-received send refused by the destination names that warehouse", () => {
  test("the sentence says «في مخزن …», not «في هذا المخزن»", async ({ page }) => {
    await page.goto(`${P}/transfer-draft?dated=1&sendFail=countDest`);
    await clickHydrated(page.getByRole("button", { name: "أرسل التحويل" }));
    await page.getByRole("dialog").getByRole("button", { name: "أرسل التحويل" }).click();
    await expect(page.getByRole("dialog")).toContainText(/جُرد في مخزن \S+/);
    await expect(page.getByRole("dialog")).not.toContainText("في هذا المخزن");
  });
});

test.describe("the receive dialog keeps the «not before the send date» hint beside the past-date hint", () => {
  test("both are shown for a past receive day", async ({ page }) => {
    await page.goto(`${P}/transfer-receive?receiveDate=past`);
    await expect(page.getByText(PAST_HINT)).toBeVisible();
    await expect(page.getByText(/لا يسبق تاريخ الإرسال \(01\/12\/2026\)/)).toBeVisible();
  });
});

test.describe("print: transfers and write-offs carry their document date", () => {
  for (const [name, url, texts] of [
    ["a received transfer", `${P}/transfer-received`, ["تاريخ الإرسال", "01/12/2026"]],
    ["a posted write-off", `${P}/write-off-posted`, ["تاريخ المستند", "26/11/2026"]],
    ["a sent transfer (the date value, not only the label)", `${P}/transfer-receive`, ["تاريخ الإرسال"]],
  ] as const) {
    test(`${name}: the header with the date is visible when printing`, async ({ page }) => {
      await page.goto(url);
      await page.emulateMedia({ media: "print" });
      // unified printing: the screen's header is hidden on paper and the printed document (PrintDocument) carries the same dates
      for (const t of texts) await expect(page.locator("main").first().getByText(t, { exact: false }).filter({ visible: true }).first()).toBeVisible();
    });
  }
});

test("print: a sent transfer's «send date» fact holds the date itself", async ({ page }) => {
  await page.goto(`${P}/transfer-receive`);
  await page.emulateMedia({ media: "print" });
  await expect(page.locator("main").first().locator("dt", { hasText: "تاريخ الإرسال" }).first().locator("xpath=following-sibling::dd[1]")).toHaveText("01/12/2026");
});

// Screenshots for review: both sizes, prefix 12-.
test.describe("document date: screenshots", () => {
  const SHOTS: [string, string][] = [
    ["12-voucher-past-date-hint", `${P}/issue-voucher-new?filled=1&dated=1`],
    ["12-voucher-draft-past-date", `${P}/receipt-voucher-draft?dated=1`],
    ["12-transfer-receive-date", `${P}/transfer-receive?receiveDate=past`],
    ["12-transfer-receive-closed-period", `${P}/transfer-receive?refused=period`],
    ["12-voucher-post-closed-period", `${P}/issue-voucher-draft?dated=1&error=period`],
    ["12-write-off-past-date", `${P}/write-off-new?dated=1`],
    ["12-transfer-past-date", `${P}/transfer-new?dated=1`],
    ["12-lists-voucher-date", `${P}/issue-vouchers`],
    ["13-voucher-post-refused-before-count", `${P}/issue-voucher-draft?dated=1&error=count`],
    ["13-voucher-post-refused-before-opening", `${P}/issue-voucher-draft?dated=1&error=opening`],
    ["13-transfer-receive-refused-before-count", `${P}/transfer-receive?refused=count`],
    ["13-voucher-post-refused-count-today", `${P}/issue-voucher-draft?dated=1&error=countToday`],
  ];
  for (const [size, viewport] of Object.entries(SIZES)) {
    for (const [name, url] of SHOTS) {
      test(`${name} @${size}`, async ({ page }) => {
        mkdirSync(DIR, { recursive: true });
        await page.setViewportSize(viewport);
        await page.goto(url);
        await expect(page.getByRole("heading", { level: 1 }).first()).toBeVisible();
        if (name === "13-transfer-receive-refused-before-count") {
          await clickHydrated(page.getByRole("button", { name: "كل السطور وصلت كاملة" }));
          await page.getByRole("button", { name: "استلم التحويل" }).click();
          await expect(page.getByText(/CNT-MAIN-000007/)).toBeVisible();
        }
        if (name === "12-transfer-receive-closed-period") {
          await clickHydrated(page.getByRole("button", { name: "كل السطور وصلت كاملة" }));
          await page.getByRole("button", { name: "استلم التحويل" }).click();
          await expect(page.getByText(CLOSED_26)).toBeVisible();
        }
        await page.waitForTimeout(300);
        expect(await noSideScroll(page)).toBe(true);
        await page.screenshot({ path: `${DIR}/${name}-${size}.png`, fullPage: size === "mobile" });
      });
    }
  }
});
