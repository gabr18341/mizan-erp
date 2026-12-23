import { expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";

import { fingerprintRows } from "../src/features/accounting/components/opening-import";
import { recordAnyway } from "./negative-cash-dialog";
import { openOptions, pickOption, selectField } from "./search-select";
import { dbSkipReason, probeSupabase } from "./support";

// The rows the opening flow below pastes, as the screen sends them (for the saved-import fingerprint).
const SENT = [
  { accountCode: "1111", debit: "1000", credit: "" },
  { accountCode: "3111", debit: "", credit: "400" },
  { accountCode: "2112", debit: "", credit: "300" },
];

// T002 Task 8: the accounting UI. DB-backed flows skip themselves (reason named) when Supabase is unreachable or would
// send real emails (e2e/support.ts); CI runs them against the local stack with E2E_REQUIRE_SUPABASE=1, where they must run.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

async function signUp(page: Page, email: string) {
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
}

/** Owner signs up and creates «بقالة الأمل»; returns the company URL. */
async function ownerWithCompany(page: Page, tag: string): Promise<string> {
  await signUp(page, testEmail(tag));
  await page.getByLabel("اسم الشركة").fill("بقالة الأمل");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  return page.url();
}

/** The owner invites an accountant who signs up and accepts; returns the accountant's page (own browser context). */
async function accountantOf(owner: Page, browser: Browser, companyUrl: string): Promise<Page> {
  const email = testEmail("acc");
  await owner.goto(`${companyUrl}/settings/members`);
  await owner.getByLabel("البريد الإلكتروني").fill(email);
  await owner.getByLabel("الدور").selectOption("accountant");
  await owner.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await owner.getByRole("button", { name: "أنشئ رابط الدعوة" }).click();
  const link = await owner.getByLabel("رابط الدعوة (ينتهي بعد 7 أيام)").inputValue();
  const ctx = await browser.newContext();
  const page = await ctx.newPage();
  await page.goto(link);
  await page.getByRole("link", { name: "أنشئ حساباً" }).click();
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.getByRole("button", { name: "اقبل الدعوة" }).click();
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  return page;
}

test.describe("accounting screens (no database needed)", () => {
  test("a dollar rate older than 24 hours shows the warn banner with «حدّثه الآن»", async ({ page }) => {
    // The stale case needs a rate entered more than a day ago, which no API can backdate; the sample-data preview renders
    // the real AppShell with such a rate.
    await page.goto("/design/expense");
    const banner = page.getByRole("status").filter({ hasText: "سعر الدولار لم يُحدّث منذ أكثر من 24 ساعة" });
    await expect(banner).toBeVisible();
    await banner.getByRole("button", { name: "حدّثه الآن" }).click();
    await expect(page.getByRole("dialog", { name: "سعر الدولار اليوم" })).toBeVisible();
    // A fresh rate shows no banner.
    await page.goto("/design/accounts");
    await expect(page.getByText("سعر الدولار لم يُحدّث منذ أكثر من 24 ساعة")).toHaveCount(0);
  });

  test("add-account dialog suggests parent code + first free digit and checks code = level", async ({ page }) => {
    await page.goto("/design/accounts");
    const dialog = page.getByRole("dialog", { name: "حساب جديد" });
    await expect(dialog).toBeVisible();
    await expect(dialog.getByLabel("الكود")).toHaveValue("5519");
    await dialog.getByLabel("الكود").fill("55191");
    await dialog.getByLabel("الكود").blur();
    await expect(dialog.getByText("الكود يجب أن يبدأ بـ 551 ويزيد عليه رقماً واحداً")).toBeVisible();
    await expect(dialog.getByRole("button", { name: "احفظ" })).toBeDisabled();
    // 522 already has nine children: the dialog says the group is full.
    await pickOption(selectField(dialog, "الحساب الرئيسي"), "522", "مصروفات التشغيل");
    await expect(dialog.getByText(/المجموعة 522 ممتلئة/)).toBeVisible();
  });

  test("opening import stopped midway: «تابع الاستيراد» offered, rows and paste locked with the owner-undo hint (I2)", async ({ page }) => {
    await page.goto("/design/opening?state=interrupted");
    await expect(page.getByTestId("opening-interrupted")).toContainText("تابع من الدفعة 3");
    await expect(page.getByRole("button", { name: "تابع الاستيراد" })).toBeVisible();
    await expect(page.getByTestId("opening-locked")).toContainText("اطلب من المالك التراجع");
    await expect(page.getByLabel("كود الحساب 1", { exact: true })).not.toBeEditable();
    await expect(page.getByLabel("مدين 1", { exact: true })).not.toBeEditable();
    await expect(page.getByLabel("لصق من جدول")).not.toBeEditable();
    await expect(page.getByRole("button", { name: "أضف سطراً" })).toBeDisabled();
    await expect(page.getByRole("button", { name: "افحص" })).toBeDisabled();
    // stopped at batch 1 (its answer lost): still locked, and the message does not claim anything was or was not saved
    await page.goto("/design/opening?state=interrupted-first");
    await expect(page.getByTestId("opening-interrupted")).toContainText("ربما حُفظت الدفعة الأولى وربما لا");
    await expect(page.getByTestId("opening-interrupted")).not.toContainText("0 دفعة");
    await expect(page.getByTestId("opening-locked")).toContainText("اضغط «تابع الاستيراد» أولاً");
    await expect(page.getByLabel("دائن 3", { exact: true })).not.toBeEditable();
    await expect(page.getByLabel("لصق من جدول")).not.toBeEditable();
    await expect(page.getByRole("button", { name: "تابع الاستيراد" })).toBeEnabled();
    // an earlier import of these rows that cannot be continued: blocked until acknowledged
    await page.goto("/design/opening?state=resume-blocked");
    await expect(page.getByTestId("opening-resume-blocked")).toContainText("سنة مالية سابقة");
    await expect(page.getByRole("button", { name: "افحص" })).toBeDisabled();
    await page.getByRole("button", { name: "فهمت، سأراجع القيود" }).click();
    await expect(page.getByTestId("opening-resume-blocked")).toHaveCount(0);
    await expect(page.getByRole("button", { name: "افحص" })).toBeEnabled();
    // T002C: an unfinished import of an earlier fiscal year blocks the screen; the owner is offered the undo of THAT year
    await page.goto("/design/opening?state=previous-incomplete");
    const prev = page.getByTestId("opening-previous-incomplete");
    await expect(prev).toContainText("لسنة 2025 توقّف قبل أن يكتمل");
    await expect(prev).toContainText("طُبّقت دفعتان من 5");
    await expect(page.getByRole("button", { name: "افحص" })).toBeDisabled();
    await expect(page.getByRole("button", { name: "طبّق", exact: true })).toBeDisabled();
    await expect(prev).toContainText("حتى تتراجع عنه");
    // rows and paste are closed too while the block shows
    await expect(page.getByLabel("مدين 1", { exact: true })).not.toBeEditable();
    await expect(page.getByLabel("لصق من جدول")).not.toBeEditable();
    await expect(page.getByRole("button", { name: "أضف سطراً" })).toBeDisabled();
    // the only undo button is the one in the block (the page's own undo is hidden while it shows)
    await expect(page.getByRole("button", { name: "تراجع عن الأرصدة الافتتاحية" })).toHaveCount(1);
    await page.getByRole("button", { name: "تراجع عن الأرصدة الافتتاحية" }).click();
    await expect(page.getByRole("dialog", { name: "تراجع عن الأرصدة الافتتاحية" })).toContainText("غير المكتمل لسنة 2025");
    // the same block for a member who is not the owner: no undo, ask the owner
    await page.goto("/design/opening?state=previous-incomplete-member");
    await expect(page.getByTestId("opening-previous-incomplete")).toContainText("اطلب من المالك أن يتراجع عنه");
    await expect(page.getByRole("button", { name: "تراجع عن الأرصدة الافتتاحية" })).toHaveCount(0);

    // while applying nothing is locked-with-hint (it is simply busy); the progress says which batch
    await page.goto("/design/opening?state=progress");
    await expect(page.getByTestId("opening-progress")).toHaveText("جارٍ التطبيق: الدفعة 2 من 5");
    await expect(page.getByTestId("opening-locked")).toHaveCount(0);
  });

  test("journal editor: unbalanced => post disabled and the difference shown; balanced => post enabled", async ({ page }) => {
    await page.goto("/design/journal");
    // Every line control is reachable by its full name (the same locators the DB flow uses).
    await expect(page.getByLabel("مدين — السطر 1", { exact: true })).toHaveValue("600000");
    await expect(selectField(page, "الحساب — السطر 3")).toHaveValue(/.+/);
    await page.getByLabel("دائن — السطر 3", { exact: true }).fill("٦٤٠٬٠٠٠");
    await expect(page.getByTestId("journal-difference")).toContainText("5,000.00");
    await expect(page.getByRole("button", { name: "رحّل القيد" })).toBeDisabled();
    await page.goto("/design/journal-balanced");
    await expect(page.getByText("القيد متوازن")).toBeVisible();
    await expect(page.getByRole("button", { name: "رحّل القيد" })).toBeEnabled();
  });

  test("control accounts (T003 Task CA): the journal picker will not take 1141, the chart tags them «مراقبة»", async ({ page }) => {
    await page.goto("/design/journal");
    // the searchable picker lists a control account greyed out (aria-disabled): it is shown, and cannot be chosen
    const picker = selectField(page, "الحساب — السطر 1");
    const before = await picker.inputValue();
    const list = await openOptions(picker);
    const inv = list.getByRole("option", { name: "1141" });
    await expect(inv).toHaveText(/مراقبة/);
    await expect(inv).toHaveAttribute("aria-disabled", "true");
    await expect(list.getByRole("option", { name: "1131" })).toHaveAttribute("aria-disabled", "true");
    await expect(list.getByRole("option", { name: "5221" })).not.toHaveAttribute("aria-disabled", "true");
    // a click on it changes nothing: the list stays open and the line keeps its account (force: the option is aria-disabled)
    await inv.click({ force: true });
    await expect(picker).toHaveAttribute("aria-expanded", "true");
    await page.keyboard.press("Escape");
    await expect(picker).toHaveValue(before);
    // nor does the keyboard: typing its number then Enter or Tab picks nothing (it is the only match, and it cannot be chosen)
    await picker.fill("1141");
    await picker.press("Enter");
    await expect(picker).toHaveAttribute("aria-expanded", "true");
    await picker.press("Tab");
    await expect(picker).toHaveValue(before);
    await page.goto("/design/accounts");
    for (const code of ["1131", "1141", "2111"]) await expect(page.getByTestId(`control-tag-${code}`)).toHaveText("مراقبة");
    await expect(page.getByTestId("control-tag-1111")).toHaveCount(0);
  });

  test("trial balance preview: per-branch breakdown and the 3214 warning with a link to opening balances", async ({ page }) => {
    await page.goto("/design/trial-balance");
    await expect(page.getByTestId("opening-warning")).toContainText("250,000.00");
    await expect(page.getByRole("main").getByRole("link", { name: "الأرصدة الافتتاحية" })).toBeVisible();
    await expect(page.getByTestId("branch-breakdown")).toHaveCount(2);
  });

  test("inter-branch: reconciliation shows a mismatched pair and the company total; a branch sheet reclassifies 1155", async ({ page }) => {
    await page.goto("/design/interbranch");
    await expect(page.getByRole("heading", { name: "مطابقة الفروع", level: 1 })).toBeVisible();
    const pairs = page.getByTestId("interbranch-pair");
    await expect(pairs).toHaveCount(2);
    await expect(pairs.first()).toContainText("غير مطابق — الفرق 50,000.00");
    await expect(pairs.nth(1)).toContainText("مطابق");
    await expect(page.getByTestId("interbranch-pairs-legend")).toContainText("موجب = له على الفرع المقابل");
    await expect(page.getByTestId("interbranch-total")).toContainText("رصيد الشركة (يجب أن يكون صفراً)");
    await expect(page.getByTestId("interbranch-warning")).toContainText("50,000.00");

    // Narrowed to one branch: the neutral label, never "must be zero".
    await page.goto("/design/interbranch-partial");
    await expect(page.getByTestId("interbranch-total")).toContainText("مجموع الفروع الظاهرة");
    await expect(page.getByTestId("interbranch-total")).not.toContainText("يجب أن يكون صفراً");

    await page.goto("/design/branch-balance-sheet");
    await expect(page.getByTestId("interbranch-warning")).toBeVisible();
    await expect(page.getByRole("link", { name: "مطابقة الفروع" })).toHaveAttribute("href", /\/accounting\/reports\/interbranch$/);
    // consolidated (first table) has no 1155; Khartoum's credit 1155 is a positive liability row tagged «مُعاد تصنيفه»
    const consolidated = page.locator("table").first();
    await expect(consolidated.getByRole("row").filter({ hasText: "1155" })).toHaveCount(0);
    const re = page.getByTestId("reclassified-row");
    await expect(re).toHaveCount(1);
    await expect(re).toContainText("مُعاد تصنيفه");
    await expect(re).toContainText("1,000,000.00");
    await expect(re).not.toContainText("-");
  });

  test("mobile (390px): accounting previews do not overflow the page", async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    for (const path of ["/design/accounts", "/design/journal", "/design/vouchers", "/design/expense", "/design/trial-balance",
      "/design/balance-sheet", "/design/periods", "/design/interbranch", "/design/branch-balance-sheet"]) {
      await page.goto(path);
      const w = await page.evaluate(() => ({ scroll: document.documentElement.scrollWidth, inner: window.innerWidth }));
      expect(w.scroll, path).toBeLessThanOrEqual(w.inner);
    }
  });
});

test.describe("accounting flows (need the database)", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("owner updates the dollar rate typing ٢٬٦٥٠ and sees 2,650 (Review Focus 5)", async ({ page }) => {
    await ownerWithCompany(page, "rate");
    await page.getByRole("button", { name: /حدّث سعر الدولار/ }).click();
    const dialog = page.getByRole("dialog", { name: "سعر الدولار اليوم" });
    await dialog.getByLabel("سعر الدولار بالجنيه").fill("٢٬٦٥٠");
    await dialog.getByRole("button", { name: "احفظ السعر" }).click();
    await expect(page.getByTestId("usd-rate")).toHaveText("2,650");
    await expect(page.getByText("سعر الدولار لم يُحدّث منذ أكثر من 24 ساعة")).toHaveCount(0);
  });

  test("accountant: unbalanced entry cannot be posted; balanced entry posts and shows in the trial balance", async ({ page, browser }) => {
    const companyUrl = await ownerWithCompany(page, "jv");
    const acc = await accountantOf(page, browser, companyUrl);
    await acc.goto(`${companyUrl}/accounting/journals/new`);
    await acc.getByLabel("البيان").fill("إيجار ديسمبر");
    await pickOption(selectField(acc, "الحساب — السطر 1"), "5221", "الإيجارات");
    await acc.getByLabel("مدين — السطر 1", { exact: true }).fill("600000");
    await pickOption(selectField(acc, "الحساب — السطر 2"), "1111", "الخزينة الرئيسية");
    await acc.getByLabel("دائن — السطر 2", { exact: true }).fill("٥٩٠٠٠٠");
    await expect(acc.getByTestId("journal-difference")).toContainText("10,000.00");
    await expect(acc.getByText("القيد غير متوازن")).toBeVisible();
    await expect(acc.getByRole("button", { name: "رحّل القيد" })).toBeDisabled();

    await acc.getByLabel("دائن — السطر 2", { exact: true }).fill("600,000");
    await expect(acc.getByText("القيد متوازن")).toBeVisible();
    await acc.getByRole("button", { name: "رحّل القيد" }).click();
    await recordAnyway(acc); // 600,000 out of an empty box
    await expect(acc.getByText(/رُحّل القيد JV-/)).toBeVisible({ timeout: 20_000 });

    await acc.goto(`${companyUrl}/accounting/reports/trial-balance`);
    const rent = acc.getByRole("row").filter({ hasText: "الإيجارات" }).filter({ hasText: "5221" });
    await expect(rent).toContainText("600,000.00");
    await expect(acc.getByText("الميزان متوازن")).toBeVisible();
    await acc.context().close();
  });

  test("accountant: 1141 cannot be picked in a manual journal; the server refuses it with the control-account message", async ({ page, browser }) => {
    const companyUrl = await ownerWithCompany(page, "ctl");
    const acc = await accountantOf(page, browser, companyUrl);
    await acc.goto(`${companyUrl}/accounting/journals/new`);
    const picker = selectField(acc, "الحساب — السطر 1");
    const list = await openOptions(picker);
    await expect(list.getByRole("option", { name: "1141" })).toHaveAttribute("aria-disabled", "true");
    await expect(list.getByRole("option", { name: "1131" })).toHaveAttribute("aria-disabled", "true");
    await list.getByRole("option", { name: "1141" }).click({ force: true });
    await expect(picker).toHaveAttribute("aria-expanded", "true"); // nothing chosen
    await acc.keyboard.press("Escape");
    await expect(picker).toHaveValue("");
    // force the value the screen would never offer, at the request: line 1 is chosen as 5221 on the screen, and the post's request is
    // rewritten to carry 1141's id. The server stays the authority. The ids are read from the page's own data (the accounts it was given).
    const html = await acc.content();
    const idOf = (code: string) => {
      const m = html.match(new RegExp(String.raw`\\?"id\\?":\\?"([0-9a-f-]{36})\\?",\\?"parentId\\?":(?:null|\\?"[0-9a-f-]{36}\\?"),\\?"code\\?":\\?"${code}\\?"`));
      expect(m, `the page's data holds account ${code}`).not.toBeNull();
      return m![1]!;
    };
    const [rent, control] = [idOf("5221"), idOf("1141")];
    expect(rent).not.toBe(control);
    let rewritten = 0;
    await acc.route("**/accounting/journals/new", async (route) => {
      const body = route.request().postData();
      if (route.request().method() !== "POST" || !body?.includes(rent)) return route.continue();
      rewritten++;
      return route.continue({ postData: body.split(rent).join(control) });
    });
    await acc.getByLabel("البيان").fill("محاولة على حساب مراقبة");
    await pickOption(picker, "5221", "الإيجارات");
    await acc.getByLabel("مدين — السطر 1", { exact: true }).fill("100");
    await pickOption(selectField(acc, "الحساب — السطر 2"), "1111", "الخزينة الرئيسية");
    await acc.getByLabel("دائن — السطر 2", { exact: true }).fill("100");
    await acc.getByRole("button", { name: "رحّل القيد" }).click();
    await expect(acc.getByText("حساب مراقبة: يتغذى من المستندات وحدها، فلا يقبل قيداً يدوياً ولا ربطاً بدور آخر")).toBeVisible({ timeout: 20_000 });
    expect(rewritten).toBeGreaterThan(0);
    await acc.context().close();
  });

  test("add-account dialog starts over after a save: no stale parent or code (final review I3)", async ({ page }) => {
    const companyUrl = await ownerWithCompany(page, "coa");
    await page.goto(`${companyUrl}/accounting/accounts`);
    await page.getByRole("button", { name: "أضف حساب" }).click();
    let dialog = page.getByRole("dialog", { name: "حساب جديد" });
    await pickOption(selectField(dialog, "الحساب الرئيسي"), "551", "مصروفات متنوعة");
    await expect(dialog.getByLabel("الكود")).toHaveValue("5519");
    await dialog.getByLabel("الاسم بالعربية").fill("مصروفات طارئة");
    await dialog.getByRole("button", { name: "احفظ" }).click();
    await expect(page.getByText("حُفظ الحساب")).toBeVisible({ timeout: 20_000 });
    await expect(page.getByRole("row").filter({ hasText: "5519" })).toBeVisible();

    await page.getByRole("button", { name: "أضف حساب" }).click();
    dialog = page.getByRole("dialog", { name: "حساب جديد" });
    await expect(selectField(dialog, "الحساب الرئيسي")).toHaveValue("");
    await expect(dialog.getByLabel("الكود")).toHaveValue("");
    await expect(dialog.getByLabel("الاسم بالعربية")).toHaveValue("");
    await expect(dialog.getByRole("button", { name: "احفظ" })).toBeDisabled();
    // the suggestion is recomputed from the refreshed chart: 551 now holds 5511..5519
    await pickOption(selectField(dialog, "الحساب الرئيسي"), "551", "مصروفات متنوعة");
    await expect(dialog.getByText(/المجموعة 551 ممتلئة/)).toBeVisible();
  });

  test("owner imports opening balances in two batches (test batch size 2), then undoes them", async ({ page }) => {
    // The e2e server sets MIZAN_E2E_OPENING_BATCH_SIZE=2 (playwright.config.ts), so three rows make two batches.
    const companyUrl = await ownerWithCompany(page, "obb");
    // the import ids the screen sends (server-action bodies), in order
    const importIds: string[] = [];
    page.on("request", (r) => {
      const m = /"importId":"([0-9a-f-]{36})"/.exec(r.postData() ?? "");
      if (m && importIds.at(-1) !== m[1]) importIds.push(m[1]);
    });
    await page.goto(`${companyUrl}/accounting/opening`);
    await page.getByLabel("لصق من جدول").fill("1111\t\t1000\t\n3111\t\t\t400\n2112\t\t\t300");
    await page.getByRole("button", { name: "حوّل إلى سطور" }).click();
    await page.getByRole("button", { name: "افحص" }).click();
    await expect(page.getByText(/السطور سليمة/)).toBeVisible({ timeout: 20_000 });
    // the check already shows what 3214 will hold once BOTH batches are in (1000 - 400 - 300)
    await expect(page.getByTestId("opening-warning")).toContainText("300.00");
    await expect(page.getByRole("button", { name: "تراجع عن الأرصدة الافتتاحية" })).toHaveCount(0);
    await page.getByRole("button", { name: "طبّق", exact: true }).click();
    const confirm = page.getByRole("dialog", { name: "طبّق" });
    await expect(confirm).toContainText("على دفعتين");
    await confirm.getByRole("button", { name: "طبّق" }).click();
    await expect(page.getByText(/طُبّقت الأرصدة الافتتاحية في قيدين/)).toBeVisible({ timeout: 30_000 });
    await expect(page.getByTestId("opening-warning")).toContainText("300.00");

    // checking the same rows again: the year already has its opening balances
    await page.getByRole("button", { name: "افحص" }).click();
    await expect(page.getByText(/طُبّقت الأرصدة الافتتاحية لهذه السنة من قبل/)).toBeVisible({ timeout: 20_000 });

    await page.getByRole("button", { name: "تراجع عن الأرصدة الافتتاحية" }).click();
    const undo = page.getByRole("dialog", { name: "تراجع عن الأرصدة الافتتاحية" });
    await expect(undo).toContainText("سيُعكس كل قيد");
    await undo.getByLabel("سبب التراجع").fill("الملف فيه خطأ");
    await undo.getByRole("button", { name: "تراجع عن الأرصدة الافتتاحية" }).click();
    await expect(page.getByText(/تم التراجع عن الأرصدة الافتتاحية \(قيدان\)/)).toBeVisible({ timeout: 20_000 });

    // I1 (wiring of «افحص»): this browser still remembers the undone import for these rows (as after an interruption
    // here and an undo on the owner's other device). The check must forget it and go on as a new import.
    const companyId = new URL(companyUrl).pathname.split("/")[1];
    await page.evaluate(({ key, value }) => localStorage.setItem(key, value), {
      key: `mizan:opening-import:${companyId}`,
      value: JSON.stringify({ importId: importIds[0], fingerprint: fingerprintRows(SENT), batchSize: 2, batchCount: 2, applied: 1 }),
    });
    // I1 (round 5): the undone import is NOT silently re-planned: the check is blocked with the review message
    await page.getByRole("button", { name: "افحص" }).click();
    await expect(page.getByTestId("opening-resume-blocked")).toContainText("مرة ثانية", { timeout: 20_000 });
    await expect(page.getByText(/السطور سليمة/)).toHaveCount(0);
    await expect(page.getByRole("button", { name: "افحص" })).toBeDisabled();
    expect(await page.evaluate((key) => localStorage.getItem(key), `mizan:opening-import:${companyId}`)).toBeNull();
    expect(importIds.at(-1)).toBe(importIds[0]);
    // after acknowledging, «افحص» checks the rows as a new import
    await page.getByRole("button", { name: "فهمت، سأراجع القيود" }).click();
    await page.getByRole("button", { name: "افحص" }).click();
    await expect(page.getByText(/السطور سليمة/)).toBeVisible({ timeout: 20_000 });
    expect(importIds.at(-1)).not.toBe(importIds[0]);
  });

  test("a definite refusal of batch 1 (period closed) returns to editing the rows; nothing is kept to resume (F2/M5)", async ({ page }) => {
    const companyUrl = await ownerWithCompany(page, "obr");
    const companyId = new URL(companyUrl).pathname.split("/")[1];
    // close January: the opening entry is dated 1 January, so apply refuses with PERIOD_CLOSED (validate does not look)
    await page.goto(`${companyUrl}/accounting/periods`);
    await page.getByRole("button", { name: /^أقفل/ }).first().click();
    await page.getByRole("dialog", { name: "أقفل" }).getByRole("button", { name: "أقفل" }).click();
    await expect(page.getByText("أُقفلت الفترة")).toBeVisible({ timeout: 20_000 });

    await page.goto(`${companyUrl}/accounting/opening`);
    await page.getByLabel("لصق من جدول").fill("1111\t\t1000\t\n3111\t\t\t400\n2112\t\t\t300");
    await page.getByRole("button", { name: "حوّل إلى سطور" }).click();
    await page.getByRole("button", { name: "افحص" }).click();
    await expect(page.getByText(/السطور سليمة/)).toBeVisible({ timeout: 20_000 });
    await page.getByRole("button", { name: "طبّق", exact: true }).click();
    await page.getByRole("dialog", { name: "طبّق" }).getByRole("button", { name: "طبّق" }).click();
    await expect(page.getByText("الفترة مقفلة — غيّر التاريخ إلى فترة مفتوحة، أو يعيد المالك فتح الفترة")).toBeVisible({ timeout: 30_000 });

    // the edit branch of run(): not «stopped» (no resume, no lock), the rows can be corrected, nothing saved to resume
    await expect(page.getByRole("button", { name: "تابع الاستيراد" })).toHaveCount(0);
    await expect(page.getByTestId("opening-locked")).toHaveCount(0);
    await expect(page.getByLabel("مدين 1", { exact: true })).toBeEditable();
    await expect(page.getByLabel("لصق من جدول")).toBeEditable();
    await expect(page.getByRole("button", { name: "افحص" })).toBeEnabled();
    expect(await page.evaluate((key) => localStorage.getItem(key), `mizan:opening-import:${companyId}`)).toBeNull();
    await expect(page.getByRole("button", { name: "تراجع عن الأرصدة الافتتاحية" })).toHaveCount(0);

    // nav N3: the refusal carries its action, to the periods page and back here (principles 1 and 2)
    const fix = page.getByRole("alert").getByRole("link", { name: "أعد فتح الفترة", exact: true });
    await expect(fix).toHaveAttribute("href", `/${companyId}/accounting/periods?return=${encodeURIComponent(`/${companyId}/accounting/opening`)}`);
    await fix.click();
    await page.getByRole("link", { name: "ارجع إلى حيث كنت" }).click();
    await expect(page).toHaveURL(new RegExp(`/${companyId}/accounting/opening$`));
  });

  test("batch 1 saved but its answer lost: rows locked at batch 1, «تابع الاستيراد» replays it and finishes (F1/F3)", async ({ page }) => {
    const companyUrl = await ownerWithCompany(page, "obl");
    await page.goto(`${companyUrl}/accounting/opening`);
    await page.getByLabel("لصق من جدول").fill("1111\t\t1000\t\n3111\t\t\t400\n2112\t\t\t300");
    await page.getByRole("button", { name: "حوّل إلى سطور" }).click();
    await page.getByRole("button", { name: "افحص" }).click();
    await expect(page.getByText(/السطور سليمة/)).toBeVisible({ timeout: 20_000 });
    // every apply call of batch 1 reaches the server (and commits / replays) but its answer never reaches the browser
    let lost = 0;
    await page.route("**/*", async (route) => {
      const r = route.request();
      if (r.method() === "POST" && /"batchNo":1\b/.test(r.postData() ?? "")) {
        await route.fetch();
        lost++;
        await route.abort("connectionreset");
        return;
      }
      await route.continue();
    });
    await page.getByRole("button", { name: "طبّق", exact: true }).click();
    await page.getByRole("dialog", { name: "طبّق" }).getByRole("button", { name: "طبّق" }).click();
    await expect(page.getByTestId("opening-interrupted")).toContainText("ربما حُفظت الدفعة الأولى وربما لا", { timeout: 30_000 });
    expect(lost).toBeGreaterThanOrEqual(1);
    await expect(page.getByLabel("مدين 1", { exact: true })).not.toBeEditable();
    await expect(page.getByTestId("opening-locked")).toContainText("اضغط «تابع الاستيراد» أولاً");

    await page.unroute("**/*");
    await page.getByRole("button", { name: "تابع الاستيراد" }).click();
    // the screen reports the end of the import (its count is the plan's, not server data)
    await expect(page.getByText(/طُبّقت الأرصدة الافتتاحية/)).toBeVisible({ timeout: 30_000 });
    // server data: batch 1 (1111, 3111) is in the books ONCE (replayed, not posted twice) and batch 2 (2112) once
    await page.goto(`${companyUrl}/accounting/reports/trial-balance`);
    await expect(page.getByText("الميزان متوازن")).toBeVisible({ timeout: 20_000 });
    const tbRow = (code: string) => page.getByRole("row").filter({ hasText: new RegExp(`(^|\\D)${code}(\\D|$)`) }).first();
    await expect(tbRow("1111")).toContainText("1,000.00");
    await expect(tbRow("1111")).not.toContainText("2,000.00");
    await expect(tbRow("3111")).toContainText("400.00");
    await expect(tbRow("3111")).not.toContainText("800.00");
    await expect(tbRow("2112")).toContainText("300.00");
    await expect(tbRow("2112")).not.toContainText("600.00");
  });

  test("merchant «دفعت مصروف» shows «دفعت مصروف كهرباء» in latest activity, never «سند صرف»", async ({ page }) => {
    const companyUrl = await ownerWithCompany(page, "exp");
    await page.getByRole("link", { name: "دفعت مصروف" }).first().click();
    await expect(page).toHaveURL(`${companyUrl}/expense`);
    await page.getByLabel("المبلغ").fill("٤٥٬٠٠٠");
    await pickOption(selectField(page, "نوع المصروف"), "كهرباء");
    await page.getByRole("button", { name: "سجّل المصروف" }).click();
    await recordAnyway(page); // the box is empty
    await expect(page.getByText("تم تسجيل المصروف")).toBeVisible({ timeout: 20_000 });
    const recent = page.getByTestId("recent-activity");
    await expect(recent).toContainText("دفعت مصروف كهرباء");
    await expect(recent).toContainText("45,000");
    await expect(page.getByText("سند صرف")).toHaveCount(0);
  });
});
