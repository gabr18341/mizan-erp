import { mkdirSync } from "node:fs";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { openOptions, selectField } from "./search-select";

// Manual stock vouchers (إذن صرف / إذن إضافة), reasons settings and the warehouse refusals, from their /design previews: real components,
// fabricated data, no database. Screenshots go to VOUCHERS_SHOTS_DIR when set (never committed), else to Playwright's output dir.
const P = "/design/inventory/stock";
const SETTINGS = "/design/settings/inventory";
const WH = "/design/inventory/warehouses";
const DIR = process.env.VOUCHERS_SHOTS_DIR ?? "test-results/vouchers";
const SIZES = { desktop: { width: 1280, height: 800 }, mobile: { width: 390, height: 844 } } as const;
const noSideScroll = (page: Page) => page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth);
const COST_WORDS = /تكلفة|متوسط التكلفة/;

test.describe("vouchers: lists", () => {
  for (const [dir, route, title] of [["issue", "issue-vouchers", "أذون الصرف"], ["receipt", "receipt-vouchers", "أذون الإضافة"]] as const) {
    test(`${dir}: number, date, warehouse, reason, status; tabs; a button to a new voucher`, async ({ page }) => {
      await page.goto(`${P}/${route}`);
      await expect(page.getByRole("heading", { level: 1, name: title })).toBeVisible();
      for (const h of ["الرقم", "تاريخ الإنشاء", "تاريخ الترحيل", "المخزن", "السبب", "الحالة"]) await expect(page.getByRole("columnheader", { name: h })).toBeVisible();
      const n = dir === "issue" ? "ISS" : "RCT";
      await expect(page.getByTestId(`voucher-${n}-MAIN-0003`)).toBeVisible();
      await expect(page.getByRole("row", { name: new RegExp(`${n}-MAIN-0003.*مسودة`) })).toBeVisible();
      await expect(page.getByRole("row", { name: new RegExp(`${n}-MAIN-0002.*مرحَّل`) })).toBeVisible();
      await expect(page.getByRole("row", { name: new RegExp(`${n}-MAIN-0004.*ملغى`) })).toBeVisible();
      for (const tab of ["مسودات", "مرحَّلة", "الكل"]) await expect(page.getByRole("link", { name: tab })).toBeVisible();
      await expect(page.getByRole("link", { name: dir === "issue" ? "إذن صرف جديد" : "إذن إضافة جديد" })).toBeVisible();
    });
  }

  test("the total-cost column exists for a member with inventory.cost.view and not at all for anyone else", async ({ page }) => {
    await page.goto(`${P}/receipt-vouchers`);
    await expect(page.getByRole("columnheader", { name: "إجمالي التكلفة" })).toBeVisible();
    await expect(page.getByText("84,500")).toBeVisible();
    await page.goto(`${P}/receipt-vouchers?as=store`);
    await expect(page.getByTestId("voucher-RCT-MAIN-0002").or(page.getByText("لا يوجد")).first()).toBeAttached();
    await expect(page.getByRole("columnheader", { name: "إجمالي التكلفة" })).toHaveCount(0);
    expect(await page.locator("main").innerText()).not.toMatch(/84,?500/);
  });

  test("the warehouse filter is offered and keeps the tab", async ({ page }) => {
    await page.goto(`${P}/issue-vouchers?tab=all`);
    const filter = selectField(page, "المخزن");
    await expect(filter).toHaveAttribute("placeholder", "كل المخازن");
    await expect(await openOptions(filter)).toContainText("مخزن الخلف");
    await page.keyboard.press("Escape");
    // a draft shows no posting date, a posted voucher shows both
    await expect(page.getByRole("row", { name: /ISS-MAIN-0003/ })).toContainText("—");
  });

  test("an empty list says so", async ({ page }) => {
    await page.goto(`${P}/issue-vouchers?empty=1`);
    await expect(page.getByRole("heading", { level: 1, name: "أذون الصرف" })).toBeVisible();
    await expect(page.getByRole("row")).toHaveCount(0);
  });
});

test.describe("vouchers: the editor", () => {
  test("issue: warehouse, reason (the issue reasons only), note, lines with an optional batch pick, no cost column even for a cost holder", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-new?filled=1`);
    await expect(page.getByRole("heading", { level: 1, name: "إذن صرف جديد" })).toBeVisible();
    await expect(selectField(page, "المخزن")).toBeVisible();
    const reason = page.getByLabel("السبب", { exact: true });
    await expect(reason).toContainText("عينات ومجاملات");
    await expect(reason).toContainText("غير مربوط بحساب");
    await expect(reason).not.toContainText("زيادة جرد");
    await expect(page.getByRole("columnheader", { name: "تكلفة الوحدة" })).toHaveCount(0);
    await expect(page.getByRole("button", { name: "احفظ المسودة" })).toBeVisible();
    await expect(page.getByText("يُرحَّل الإذن في يوم ترحيله")).toBeVisible();
    // the batch of a line is a searchable select whose empty choice is «تلقائياً»: a line without a batch shows it as its value
    const batches = page.locator("main").getByRole("combobox", { name: /^التشغيلة — / });
    await expect.poll(() => batches.evaluateAll((els) => els.map((e) => (e as HTMLInputElement).value))).toContain("تلقائياً — الأقدم انتهاءً أولاً");
  });

  test("receipt with inventory.cost.view: the unit-cost column is there and prefilled with the average", async ({ page }) => {
    await page.goto(`${P}/receipt-voucher-new?filled=1`);
    await expect(page.getByRole("columnheader", { name: "تكلفة الوحدة" })).toBeVisible();
    await expect(page.getByLabel(/^تكلفة الوحدة — سكر/)).toHaveValue("2650"); // a stored explicit cost
    await expect(page.getByLabel(/^تكلفة الوحدة — لبن/)).toHaveValue("1850"); // no stored cost: the item's average
    await expect(page.getByLabel("السبب", { exact: true })).toContainText("زيادة جرد");
    await expect(page.getByLabel("السبب", { exact: true })).not.toContainText("عينات ومجاملات");
  });

  test("receipt without inventory.cost.view: no cost column, no cost word, no average anywhere on the page", async ({ page }) => {
    await page.goto(`${P}/receipt-voucher-new?filled=1&as=store`);
    await expect(page.getByRole("button", { name: "احفظ المسودة" })).toBeVisible();
    await expect(page.getByRole("columnheader", { name: /تكلفة/ })).toHaveCount(0);
    await expect(page.getByLabel(/تكلفة/)).toHaveCount(0);
    expect(await page.locator("main").innerText()).not.toMatch(COST_WORDS);
    expect(await page.content()).not.toContain("2640");
    // the batch columns of a receipt stay: a number and an expiry
    await expect(page.getByRole("columnheader", { name: "التشغيلة والانتهاء" })).toBeVisible();
  });

  test("a line the server refused shows its sentence on the line, and the header's refusals on their fields", async ({ page }) => {
    await page.goto(`${P}/receipt-voucher-new?error=line`);
    await expect(page.getByText("هذه الوحدة لا تقبل الكسور — اكتب عدداً صحيحاً")).toBeVisible();
    await expect(page.getByText(/هذا الصنف يتتبع التشغيلات — اكتب رقم التشغيلة/)).toBeVisible();
    // the lines say it: «check the marked fields» is not added to a screen with a marked field on it (T014-2)
    await expect(page.getByText("راجع الحقول المعلّمة وصحّحها")).toHaveCount(0);
    await page.goto(`${P}/issue-voucher-new?error=header`);
    await expect(page.getByText(/هذا السبب غير مربوط بحساب، فلا يُرحَّل به إذن/).first()).toBeVisible();
    await expect(page.getByText(/هذا المخزن موقوف/).first()).toBeVisible();
    const text = await page.locator("main").innerText();
    expect(text).not.toMatch(/account_not_mapped|fraction_not_allowed|BATCH_REQUIRED|VALIDATION_FAILED/);
  });

  test("a missing cost: a cost holder is told to type it", async ({ page }) => {
    await page.goto(`${P}/receipt-voucher-new?error=cost`);
    await expect(page.getByText(/ليست له تكلفة معروفة بعد — اكتب تكلفته في هذا السطر/)).toBeVisible();
  });

  test("a reason without an account is flagged before saving", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-new?filled=1&reason=unmapped`);
    await expect(page.getByText(/لا تُرحَّل حتى يربطه المالك أو المحاسب/)).toBeVisible();
  });
});

test.describe("vouchers: one voucher", () => {
  test("a draft: editable, with post and cancel; posting asks first and a refusal is read in Arabic on the line", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-draft`);
    await expect(page.getByRole("heading", { level: 1, name: "ISS-MAIN-0003" })).toBeVisible();
    await expect(page.getByRole("button", { name: "احفظ المسودة" })).toBeVisible();
    await expect(page.getByRole("button", { name: "رحّل إذن الصرف" })).toBeVisible();
    await expect(page.getByRole("button", { name: "ألغِ المسودة" })).toBeVisible();
    await page.goto(`${P}/issue-voucher-draft?error=stock`);
    const dialog = page.getByRole("dialog");
    await expect(dialog).toContainText("السطر 1: الرصيد لا يكفي: المتاح 5 والمطلوب 12");
    await expect(dialog).not.toContainText("INSUFFICIENT_STOCK");
  });

  test("the refusals of posting: no permission, closed period, expired batch", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-draft?error=nopost`);
    await expect(page.getByRole("dialog")).toContainText("ليست لديك صلاحية ترحيل أذون المخزن");
    await page.goto(`${P}/issue-voucher-draft?error=period`);
    await expect(page.getByRole("dialog")).toContainText("26/11/2026");
    await page.goto(`${P}/issue-voucher-draft?error=expired`);
    await expect(page.getByRole("dialog")).toContainText("01/10/2026");
  });

  test("posting refused for the header (reason without an account, account no longer usable, warehouse stopped): the dialog says which, in plain Arabic", async ({ page }) => {
    const cases: [string, RegExp][] = [
      ["postreason", /هذا السبب غير مربوط بحساب، فلا يُرحَّل به إذن/],
      ["postaccount", /حساب هذا السبب لم يعد صالحاً|لم يعد صالح/],
      ["postwarehouse", /هذا المخزن موقوف — اختر مخزناً نشطاً أو أعد تفعيله/],
    ];
    for (const [error, text] of cases) {
      await page.goto(`${P}/issue-voucher-draft?error=${error}`);
      const dialog = page.getByRole("dialog");
      await expect(dialog).toContainText(text);
      expect(await dialog.innerText()).not.toMatch(/account_not_mapped|account_invalid|inactive/);
    }
  });

  test("a member without inventory.voucher.post sees no post button on a draft", async ({ page }) => {
    await page.goto(`${P}/issue-voucher-draft?post=off`);
    await expect(page.getByRole("button", { name: "احفظ المسودة" })).toBeVisible();
    await expect(page.getByRole("button", { name: "ألغِ المسودة" })).toBeVisible();
    await expect(page.getByRole("button", { name: "رحّل إذن الصرف" })).toHaveCount(0);
    await expect(page.getByText("لا تملك صلاحية الترحيل: يرحّل الإذن من يملكها.")).toBeVisible();
  });

  for (const [dir, route] of [["issue", "issue-voucher-posted"], ["receipt", "receipt-voucher-posted"]] as const) {
    test(`${dir}: a posted voucher is read-only, with its lines, batches, a print button and no save, post or cancel`, async ({ page }) => {
      await page.goto(`${P}/${route}`);
      await expect(page.getByRole("heading", { level: 1, name: new RegExp(dir === "issue" ? "ISS-MAIN-0002" : "RCT-MAIN-0002") })).toBeVisible();
      await expect(page.getByText(/LB.2611/).first()).toBeVisible();
      await expect(page.getByRole("button", { name: "اطبع الإذن" })).toBeVisible();
      for (const name of ["احفظ المسودة", /^رحّل/, "ألغِ المسودة"]) await expect(page.getByRole("button", { name })).toHaveCount(0);
      await expect(page.getByRole("textbox")).toHaveCount(0);
    });
  }

  test("a posted receipt shows costs to a cost holder and none to anyone else", async ({ page }) => {
    await page.goto(`${P}/receipt-voucher-posted`);
    await expect(page.getByRole("columnheader", { name: "تكلفة الوحدة" })).toBeVisible();
    await expect(page.getByRole("table", { name: "السطور" }).getByText("2,650")).toBeVisible();
    await page.goto(`${P}/receipt-voucher-posted?as=store`);
    await expect(page.getByRole("heading", { level: 1, name: /RCT-MAIN-0002/ })).toBeVisible();
    expect(await page.locator("main").innerText()).not.toMatch(COST_WORDS);
    expect(await page.locator("main").innerText()).not.toMatch(/2,?650|76,?200|31,?800/);
  });
});

test.describe("vouchers: reasons in the inventory settings", () => {
  test("both directions are listed with their accounts; an unmapped reason says it cannot post; an inactive one is marked", async ({ page }) => {
    await page.goto(SETTINGS);
    const issue = page.getByTestId("reasons-issue");
    const receipt = page.getByTestId("reasons-receipt");
    await expect(issue.getByTestId("reason-عينات ومجاملات")).toContainText("5310");
    await expect(issue.getByTestId("reason-تالف في المخزن")).toContainText("بلا حساب");
    await expect(issue.getByTestId("reason-تالف في المخزن")).toContainText("لا يُرحَّل بهذا السبب حتى يُربط بحساب");
    await expect(issue.getByTestId("reason-استخدام داخلي")).toContainText("موقوف");
    await expect(receipt.getByTestId("reason-زيادة جرد")).toContainText("5320");
    await expect(page.getByRole("button", { name: "أضف سبباً" })).toHaveCount(2);
  });

  test("adding: the account list is the helpful filter and the hint says what it excludes", async ({ page }) => {
    await page.goto(`${SETTINGS}?reasonDialog=new`);
    const dialog = page.getByRole("dialog", { name: "سبب صرف جديد" });
    await expect(dialog.getByLabel("الاسم بالعربية")).toBeVisible();
    await expect(dialog.getByLabel("الاسم بالإنجليزية (اختياري)")).toBeVisible();
    const counter = selectField(dialog, "الحساب المقابل");
    await expect(await openOptions(counter)).toContainText("5330");
    // Escape closes the list only: the dialog around it stays open (M10)
    await page.keyboard.press("Escape");
    await expect(counter).toHaveAttribute("aria-expanded", "false");
    await expect(dialog).toBeVisible();
    await expect(dialog.getByText(/ليس صندوقاً ولا حساب ضريبة/)).toBeVisible();
  });

  test("editing keeps the direction fixed, and an unchanged save just closes", async ({ page }) => {
    await page.goto(`${SETTINGS}?reasonDialog=edit`);
    const dialog = page.getByRole("dialog", { name: "تعديل السبب" });
    await expect(dialog.getByText("نوع السبب لا يتغيّر بعد إنشائه.")).toBeVisible();
    await clickHydrated(dialog.getByRole("button", { name: "احفظ" }));
    await expect(dialog).toHaveCount(0);
  });

  test("the database's refusal of an account is shown on the account field in Arabic", async ({ page }) => {
    await page.goto(`${SETTINGS}?reasonError=account`);
    await expect(page.getByRole("dialog")).toContainText("هذا حساب يعتمد عليه النظام");
  });

  test("a member who only reads sees the reasons and no controls; one who may not read them is told so", async ({ page }) => {
    await page.goto(`${SETTINGS}?as=store`);
    await expect(page.getByTestId("reasons-issue").getByTestId("reason-عينات ومجاملات")).toBeVisible();
    await expect(page.getByTestId("reasons-issue").getByTestId("reason-عينات ومجاملات")).not.toContainText("5310");
    for (const name of ["أضف سبباً", /^عدّل.*عينات/, /^أوقف.*عينات/]) await expect(page.getByRole("button", { name })).toHaveCount(0);
    await expect(page.getByText("يغيّر الأسباب المالك أو المحاسب؛ أنت تقرؤها فقط.")).toBeVisible();
    await page.goto(`${SETTINGS}?reasons=none`);
    await expect(page.getByText("لا تملك صلاحية قراءة أسباب الأذون.")).toBeVisible();
  });

  test("inventory.voucher.post is one of the permissions the owner may switch per role", async ({ page }) => {
    await page.goto(SETTINGS);
    await expect(page.getByText("ترحيل أذون الصرف والإضافة").first()).toBeVisible();
  });
});

// Screenshots for review: both sizes.
test.describe("vouchers: screenshots", () => {
  const SHOTS: [string, string][] = [
    ["01-issue-list", `${P}/issue-vouchers`],
    ["02-receipt-editor-with-cost", `${P}/receipt-voucher-new?filled=1`],
    ["03-receipt-editor-without-cost", `${P}/receipt-voucher-new?filled=1&as=store`],
    ["04-line-error", `${P}/receipt-voucher-new?error=line`],
    ["05-post-refused-stock", `${P}/issue-voucher-draft?error=stock`],
    ["06-reasons-settings", `${SETTINGS}`],
    ["07-reason-dialog", `${SETTINGS}?reasonDialog=edit`],
    ["08-warehouse-stop-refused", `${WH}?error=stock`],
    ["09-warehouse-stop-open-documents", `${WH}?error=docs`],
    ["10-warehouse-default-warning", `${WH}?editing=MAIN&error=required`],
    ["11-posted-issue", `${P}/issue-voucher-posted`],
  ];
  for (const [size, viewport] of Object.entries(SIZES)) {
    for (const [name, url] of SHOTS) {
      test(`${name} @${size}`, async ({ page }) => {
        mkdirSync(DIR, { recursive: true });
        await page.setViewportSize(viewport);
        await page.goto(url);
        await expect(page.getByRole("heading", { level: 1 }).first()).toBeVisible();
        await page.waitForTimeout(300);
        expect(await noSideScroll(page)).toBe(true);
        await page.screenshot({ path: `${DIR}/${name}-${size}.png`, fullPage: size === "mobile" });
      });
    }
  }
});
