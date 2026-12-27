import { expect, test } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { openOptions, pickOption, selectField } from "./search-select";
import { notices } from "./notice";

// T003 9c — previews (no database): O21 destinations for a branch-limited member, O22 per-unit decimals and the unit form switch.
const PICKER = "أضف صنفاً بالاسم أو الرمز أو الباركود";
const PIECE = "aaaaaaaa-0000-4000-8000-000000000001";
const KILO = "aaaaaaaa-0000-4000-8000-000000000003";
const item = (id: string, code: string, name: string, unitId: string, unitName: string) => ({ id, code, nameAr: name, nameEn: null, kind: "stock", priceCurrency: "SDG",
  isWeighed: false, scaleCode: null, match: "code", matchedItemUnitId: null, units: [{ itemUnitId: `${id}-u`, unitId, nameAr: unitName, factor: "1", barcodes: [], price: null }] });

test.describe("O21: a branch-limited member chooses a destination in another branch", () => {
  test("the new transfer of the Khartoum storekeeper lists the main branch's warehouses with their branch, and no 'needs both branches' notice", async ({ page }) => {
    await page.goto("/design/inventory/stock/transfer-new?as=store");
    const to = selectField(page, "إلى مخزن");
    await expect(to).toBeEnabled();
    const list = await openOptions(to);
    await expect(list.getByRole("option", { name: "المخزن الرئيسي — الفرع الرئيسي", exact: true })).toHaveCount(1);
    await expect(list.getByRole("option", { name: "مخزن الخلف — الفرع الرئيسي", exact: true })).toHaveCount(1);
    await page.keyboard.press("Escape");
    await pickOption(to, "المخزن الرئيسي", "المخزن الرئيسي — الفرع الرئيسي");
    await expect(page.getByText("التحويل إلى فرع آخر يحتاج من يعمل على الفرعين")).toHaveCount(0);
  });
});

test.describe("O22: a quantity box takes its decimals from the unit", () => {
  test("a piece takes whole numbers (1.5 is refused at the field), a kilo takes 1.5", async ({ page }) => {
    await page.route("**/api/inventory/lookup**", (r) => {
      const q = new URL(r.request().url()).searchParams.get("q");
      const it = q === "SUG1" ? item("eeeeeeee-0000-4000-8000-000000000031", "SUG1", "سكر الأمل", PIECE, "حبة") : item("eeeeeeee-0000-4000-8000-000000000032", "LNT", "عدس سائب", KILO, "كيلو");
      return r.fulfill({ json: { ok: true, data: { items: [it], warnings: [] }, warnings: [] } });
    });
    await page.route("**/api/inventory/item-stock**", (r) => r.fulfill({ json: { ok: true, data: { itemId: new URL(r.request().url()).searchParams.get("item"), trackBatches: false, baseUnitId: "u", batches: [] }, warnings: [] } }));
    await page.goto("/design/inventory/stock/write-off-new");
    const picker = page.getByRole("combobox", { name: PICKER });
    await expect(picker).toBeEnabled();
    await picker.fill("SUG1");
    await picker.press("Enter");
    const sugar = page.getByLabel("الكمية — سكر الأمل", { exact: true });
    await expect(sugar).toHaveCount(1);
    await picker.fill("LNT");
    await picker.press("Enter");
    const lentils = page.getByLabel("الكمية — عدس سائب", { exact: true });
    await expect(lentils).toHaveCount(1);
    await sugar.fill("1.5");
    await lentils.fill("1.5");
    await lentils.press("Tab");
    await expect(sugar).toHaveAccessibleDescription(/هذه الوحدة لا تقبل الكسور — اكتب عدداً صحيحاً/);
    await expect(lentils).not.toHaveAccessibleDescription(/لا تقبل الكسور|خانة|خانات/);
    await expect(sugar).toHaveAttribute("aria-invalid", "true");
    await expect(lentils).not.toHaveAttribute("aria-invalid", "true");
  });

  test("the unit form has one switch «تقبل الكسور», off for a new unit", async ({ page }) => {
    await page.goto("/design/inventory/units");
    await clickHydrated(page.getByRole("button", { name: "وحدة جديدة" }));
    const sw = page.getByRole("switch", { name: "تقبل الكسور" });
    await expect(sw).toBeVisible();
    await expect(sw).not.toBeChecked();
  });

  test("editing «كيلو» shows the switch on", async ({ page }) => {
    await page.goto("/design/inventory/units");
    await clickHydrated(page.getByRole("button", { name: "عدّل كيلو", exact: true }));
    await expect(page.getByRole("switch", { name: "تقبل الكسور" })).toBeChecked();
  });
});

// ---------------------------------------------------------------- reports (previews: the same view and mapping as the pages)
// the cost labels of inventoryCost.reports and the sample's cost figures (write-offs, counts, valuation, item card)
const COST_WORDS = /متوسط التكلفة|تكلفة الوحدة|فرق التكلفة|قيمة الإتلاف|قيمة الزيادة|قيمة النقص|قيمة المخزون|11,100\.00|39,750|16,400|928,025|324,625|265,000|avgCost|avg_cost|cost_amount|costDiff/;

test.describe("inventory reports (previews)", () => {
  test("the hub lists ten reports for the owner and nine for a member without cost (no valuation link)", async ({ page }) => {
    await page.goto("/design/inventory/reports");
    await expect(page.getByRole("heading", { level: 2 })).toHaveCount(10);
    await expect(page.getByRole("link", { name: "تقييم المخزون بالتكلفة", exact: true })).toHaveCount(1);
    await page.goto("/design/inventory/reports?as=store");
    await expect(page.getByRole("heading", { level: 2 })).toHaveCount(9);
    await expect(page.getByRole("link", { name: "تقييم المخزون بالتكلفة", exact: true })).toHaveCount(0);
  });

  test("a member without cost: the valuation is the restricted note (no filters, no export), and no cost value, key or label reaches the page", async ({ page }) => {
    const res = await page.goto("/design/inventory/reports/valuation?as=store");
    await expect(page.getByRole("note", { name: "تقييم المخزون" })).toBeVisible();
    await expect(page.getByRole("button", { name: "اعرض" })).toHaveCount(0);
    await expect(page.getByRole("link", { name: "نزّل Excel (CSV)" })).toHaveCount(0);
    expect(await res!.text()).not.toMatch(COST_WORDS);
    for (const kind of ["write-offs", "count-differences", "item-card"]) {
      const r = await page.goto(`/design/inventory/reports/${kind}?as=store`);
      await expect(page.getByRole("button", { name: "اعرض" })).toBeVisible();
      expect(await r!.text(), kind).not.toMatch(COST_WORDS);
      await expect(page.getByRole("columnheader", { name: "القيمة", exact: true })).toHaveCount(0);
    }
  });

  test("the owner sees the cost columns and the server's totals of the mixed reports", async ({ page }) => {
    await page.goto("/design/inventory/reports/write-offs");
    await expect(page.getByRole("columnheader", { name: "القيمة", exact: true })).toHaveCount(2);
    await expect(page.getByRole("definition").filter({ hasText: /^SDG11,100\.00$/ })).toHaveCount(1);
    await page.goto("/design/inventory/reports/valuation");
    await expect(page.locator("tfoot bdi.mz-amount").filter({ hasText: /^SDG928,025\.00$/ })).toHaveCount(1);
  });

  test("a capped answer says how many lines are shown and how to narrow; a paged report links its next page", async ({ page }) => {
    await page.goto("/design/inventory/reports/expiry?state=capped");
    await expect(page.getByText("يظهر أول 40 سطراً فقط — ضيّق النتائج بالمخزن أو التصنيف أو الصنف، أو نزّل الملف.", { exact: true })).toBeVisible();
    await page.goto("/design/inventory/reports/balances?state=capped");
    await expect(page.getByRole("navigation", { name: "صفحات التقرير" }).getByRole("link", { name: "الصفحة التالية" })).toHaveAttribute("href", /after=/);
  });

  test("an empty answer has its own sentence", async ({ page }) => {
    await page.goto("/design/inventory/reports/negative-stock?state=empty");
    await expect(page.getByText("لا أرصدة سالبة.", { exact: true })).toBeVisible();
  });

  test("the filters are a plain GET form: before JavaScript loads a typed day/month/year and a reason reach the URL and come back", async ({ browser }) => {
    // the app's code never arrives (the streamed HTML's inline swap scripts still run, as they do before the bundles load), so nothing
    // hydrates: what is tested is the browser's own form submit
    const context = await browser.newContext();
    await context.route(/\/_next\/static\/.*\.js(\?|$)/, (r) => r.abort());
    const page = await context.newPage();
    await page.goto("/design/inventory/reports/write-offs");
    await page.getByLabel("من", { exact: true }).fill("01/11/2026");
    await page.getByRole("combobox", { name: "السبب", exact: true }).selectOption({ label: "تالف" });
    await page.getByRole("button", { name: "اعرض" }).click();
    await expect(page).toHaveURL(/from=01%2F11%2F2026/);
    await expect(page).toHaveURL(/reason=damaged/);
    await expect(page.getByLabel("من", { exact: true })).toHaveValue("01/11/2026");
    await expect(page.getByRole("combobox", { name: "السبب", exact: true })).toHaveValue("damaged");
    await context.close();
  });

  test("the print scope is on <html> only while a report page is shown (nothing leaks to the next page)", async ({ page }) => {
    await page.goto("/design/inventory/reports");
    await expect(page.locator("html")).not.toHaveClass(/mz-print-report/);
    await page.getByRole("link", { name: "أرصدة المخزون", exact: true }).click();
    await expect(page.getByRole("button", { name: "اطبع" })).toBeVisible();
    await expect(page.locator("html")).toHaveClass(/(^|\s)mz-print-report(\s|$)/);
    await expect(page.locator("style#mz-print-scope-page")).toHaveCount(1);
    await page.goBack();
    await expect(page.getByRole("heading", { name: "تقارير المخزون", level: 1 })).toBeVisible();
    await expect(page.locator("html")).not.toHaveClass(/mz-print-report/);
    await expect(page.locator("style#mz-print-scope-page")).toHaveCount(0);
  });
});

// C1 (fix round 1): the shared Switch and CellCheckbox are operated on the visible control, show the asked state at once (busy) and
// settle to the server's answer; the preview has no session, so the server refuses (NOT_AUTHENTICATED) and the control goes back
async function slowActions(page: import("@playwright/test").Page) {
  await page.route("**/design/settings/inventory**", async (r) => {
    if (r.request().method() === "POST") await new Promise((x) => setTimeout(x, 1500));
    return r.fallback();
  });
}
test.describe("settings controls: pointer, keyboard, pending, refusal (C1)", () => {
  test("a permission cell: clicked, it shows the asked state at once and is busy; refused, it goes back with the error", async ({ page }) => {
    await slowActions(page);
    await page.goto("/design/settings/inventory");
    const cell = page.getByRole("checkbox", { name: "رؤية التكلفة — كاشير", exact: true });
    await expect(cell).not.toBeChecked();
    await cell.click();
    await expect(cell).toBeChecked();
    await expect(cell).toHaveAttribute("aria-busy", "true");
    await expect(notices(page, "error").filter({ hasText: "سجّل دخولك ثم أعد المحاولة" })).toHaveCount(1, { timeout: 10_000 });
    await expect(cell).not.toBeChecked();
    await expect(cell).not.toHaveAttribute("aria-busy", "true");
  });
  test("the switch: its visible track takes the pointer (hit-testing), a click flips it at once, refused it goes back", async ({ page }) => {
    await slowActions(page);
    await page.goto("/design/settings/inventory");
    const sw = page.getByRole("switch", { name: "السماح بالرصيد السالب" });
    await expect(sw).toBeChecked();
    const track = page.locator(".mz-switch__track").first();
    const box = (await track.boundingBox())!;
    const hit = await page.evaluate(([x, y]) => { const el = document.elementFromPoint(x, y); return el ? `${el.tagName}:${el.getAttribute("role") ?? ""}` : ""; }, [box.x + box.width / 2, box.y + box.height / 2]);
    expect(hit).toBe("INPUT:switch");
    await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
    await expect(sw).not.toBeChecked();
    await expect(sw).toHaveAttribute("aria-busy", "true");
    await expect(notices(page, "error").filter({ hasText: "سجّل دخولك ثم أعد المحاولة" })).toHaveCount(1, { timeout: 10_000 });
    await expect(sw).toBeChecked();
  });
  test("the switch and a cell work from the keyboard (Space)", async ({ page }) => {
    await slowActions(page);
    await page.goto("/design/settings/inventory");
    const sw = page.getByRole("switch", { name: "السماح بالرصيد السالب" });
    await sw.focus();
    await page.keyboard.press("Space");
    await expect(sw).not.toBeChecked();
    await expect(notices(page, "error").filter({ hasText: "سجّل دخولك ثم أعد المحاولة" })).toHaveCount(1, { timeout: 10_000 });
    const cell = page.getByRole("checkbox", { name: "رؤية التكلفة — كاشير", exact: true });
    await cell.focus();
    await page.keyboard.press("Space");
    await expect(cell).toBeChecked();
  });
  test("the unit form's switch is clickable on its visible track", async ({ page }) => {
    await page.goto("/design/inventory/units");
    await clickHydrated(page.getByRole("button", { name: "وحدة جديدة" }));
    const sw = page.getByRole("switch", { name: "تقبل الكسور" });
    const box = (await page.getByRole("dialog").locator(".mz-switch__track").boundingBox())!;
    await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
    await expect(sw).toBeChecked();
  });
});

// I1 (fix round 1): with no ?branch=, the shell and the report say the same scope — the company, all HIS branches, or his one branch
test.describe("the shell's switcher and the report agree on the scope (I1)", () => {
  const B1 = "11111111-1111-4111-8111-111111111111";
  const B2 = "22222222-2222-4222-8222-222222222222";
  // the report's own branch line (the filter area's «الفرع» entry): the scope itself carries a test id (final fix wave), the hint follows it
  const scope = (page: import("@playwright/test").Page) => page.getByTestId("report-scope");
  test("a member limited to two branches: the switcher says «كل فروعك» and the report reads all his branches", async ({ page }) => {
    await page.goto("/design/inventory/reports/balances?as=multi");
    const sw = page.locator("#branch-switcher");
    await expect(sw).toHaveValue("all");
    await expect(sw.locator("option:checked")).toHaveText("كل فروعك");
    await expect(scope(page)).toHaveText("كل فروعك");
    await sw.selectOption(B2);
    await expect(page).toHaveURL(new RegExp(`branch=${B2}`));
    await expect(scope(page)).toHaveText("فرع الخرطوم");
    await sw.selectOption("all");
    await expect(page).toHaveURL(/balances\?as=multi$/);
  });
  test("a member limited to one branch: the switcher shows that branch, no «all» option, and the report names it", async ({ page }) => {
    await page.goto("/design/inventory/reports/balances?as=store");
    const sw = page.locator("#branch-switcher");
    await expect(sw).toHaveValue(B2);
    await expect(sw.locator("option")).toHaveText(["فرع الخرطوم"]);
    await expect(scope(page)).toHaveText("فرع الخرطوم");
  });
  test("an all-branch member: «كل الفروع» in the switcher and the whole company in the report", async ({ page }) => {
    await page.goto("/design/inventory/reports/balances");
    await expect(page.locator("#branch-switcher")).toHaveValue("all");
    await expect(page.locator("#branch-switcher option:checked")).toHaveText("كل الفروع");
    await expect(scope(page)).toHaveText("كل الفروع (الشركة كلها)");
    void B1;
  });
});

// I2 + minor (fix round 1): a refused filter value stays in its field with the error, and a choice outside the loaded list is refused
test.describe("refused filter values (I2)", () => {
  const MAIN_WH = "bbbbbbbb-0000-4000-8000-000000000001"; // المخزن الرئيسي (main branch)
  const B2 = "22222222-2222-4222-8222-222222222222";
  test("a warehouse of another branch: the field keeps it, says it is not in this branch, and nothing is read", async ({ page }) => {
    await page.goto(`/design/inventory/reports/balances?branch=${B2}&warehouse=${MAIN_WH}`);
    // the searchable field shows the refused warehouse by name; its hidden input still sends the id
    const field = selectField(page, "المخزن");
    await expect(field).toHaveValue("المخزن الرئيسي");
    await expect(page.locator('input[type="hidden"][name="warehouse"]')).toHaveValue(MAIN_WH);
    await expect(field).toHaveAccessibleDescription(/ليس من مخازن الفرع الحالي/);
    await expect(page.getByRole("table")).toHaveCount(0);
  });
  test("an unknown category id is kept in its field with the error", async ({ page }) => {
    const bogus = "99999999-9999-4999-8999-999999999999";
    await page.goto(`/design/inventory/reports/balances?category=${bogus}`);
    await expect(selectField(page, "التصنيف")).toHaveValue(bogus);
    await expect(page.locator('input[type="hidden"][name="category"]')).toHaveValue(bogus);
    await expect(selectField(page, "التصنيف")).toHaveAccessibleDescription(/ليس في القائمة/);
    await expect(page.getByRole("table")).toHaveCount(0);
  });
  test("a malformed days and date come back as typed, each with its error", async ({ page }) => {
    await page.goto("/design/inventory/reports/slow-moving?days=abc");
    await expect(page.getByLabel("عدد الأيام", { exact: true })).toHaveValue("abc");
    await expect(page.getByLabel("عدد الأيام", { exact: true })).toHaveAttribute("aria-invalid", "true");
    // N-5: a refused negative number reads «-3», not «3-» (an isolated left-to-right field)
    await page.goto("/design/inventory/reports/expiry?days=-3");
    const days = page.getByLabel("عدد الأيام", { exact: true });
    await expect(days).toHaveValue("-3");
    expect(await days.evaluate((e) => [getComputedStyle(e).direction, getComputedStyle(e).unicodeBidi])).toEqual(["ltr", "isolate"]);
    await page.goto("/design/inventory/reports/write-offs?from=99/99/2026");
    await expect(page.getByLabel("من", { exact: true })).toHaveValue("99/99/2026");
    await expect(page.getByLabel("من", { exact: true })).toHaveAttribute("aria-invalid", "true");
  });
});

// I3 (fix round 1): when the shell cannot read the caller's permissions, it opens with the most restrictive menu and says so
test.describe("permissions unavailable (I3)", () => {
  test("the shell shows only Home, a visible notice, and the page itself still renders", async ({ page }) => {
    await page.goto("/design/dashboard?perms=unavailable");
    const nav = page.getByRole("navigation", { name: "التنقل الرئيسي" });
    await expect(nav.getByRole("link")).toHaveText(["الرئيسية"]);
    await expect(page.getByRole("status").filter({ hasText: "تعذّر تحميل صلاحياتك الآن" })).toBeVisible();
    await expect(page.getByRole("main")).toBeVisible();
  });
});

// R52 (fix round 1): a non-integer factor needs a base unit that takes fractions; the form says so at the factor and sends nothing
test.describe("item form: a factor smaller than the whole-only base (R52)", () => {
  test("the sugar (piece base, whole): a carton factor of 0.5 is refused at its factor field with the advice, nothing is sent", async ({ page }) => {
    const posts: string[] = [];
    page.on("request", (r) => { if (r.method() === "POST") posts.push(r.url()); });
    await page.goto("/design/inventory/item-form");
    const factor = page.getByLabel("المعامل 2", { exact: true });
    await factor.fill("0.5");
    await expect(factor).toHaveAccessibleDescription(/أصغر وحدة/);
    await page.getByRole("button", { name: "احفظ الصنف" }).click();
    await expect(factor).toHaveAttribute("aria-invalid", "true");
    expect(posts).toHaveLength(0);
    await factor.fill("24");
    await expect(factor).not.toHaveAttribute("aria-invalid", "true");
  });
});

// fix round 1, minors (UI review 2, 4, 9, 10, 14, 15, 16 and the coordinator's screenshot review)
test.describe("report and settings minors (fix round 1)", () => {
  const R = "/design/inventory/reports";
  test("a bad ?after= says so, with a link to the first page, instead of a blank body (minor 2)", async ({ page }) => {
    await page.goto(`${R}/balances?after=@@@`);
    const alert = page.getByRole("main").getByRole("status").filter({ hasText: "رابط الصفحة هذا لم يعد صالحاً" });
    await expect(alert).toBeVisible();
    await expect(alert.getByRole("link", { name: "الصفحة الأولى" })).toHaveAttribute("href", `${R}/balances`);
  });
  test("the item card shows on screen the period the server used (minor 4)", async ({ page }) => {
    await page.goto(`${R}/item-card`);
    const period = page.getByRole("main").getByRole("definition").filter({ hasText: /^من 01\/01\/2026 إلى 04\/12\/2026$/ });
    await expect(period).toBeVisible();
  });
  test("one currency form: the in-transit value reads SDG like the table, never «ج.س» (screenshot review, minor 9)", async ({ page }) => {
    await page.goto(`${R}/valuation`);
    const note = page.getByRole("main").getByText(/^في الطريق \(خارج قيمة الأصناف\):/);
    await expect(note).toContainText("SDG");
    await expect(page.getByRole("main")).not.toContainText("ج.س");
  });
  test("an item's name and code sit on one line in one cell (screenshot review 04, 51)", async ({ page }) => {
    await page.goto(`${R}/valuation`);
    const cell = page.getByRole("row").nth(1).getByRole("cell").first();
    const value = cell.locator(":scope > *");
    await expect(value).toHaveCount(1);
    await expect(value).toHaveText(/^سكر الأمل 1 كيلو\s*SUG1$/);
    expect((await value.boundingBox())!.height).toBeLessThan(32);   // one line, not name above code
  });
  test("phones: a quantity and its unit are one value, never the unit in the label column (minor 10)", async ({ browser }) => {
    const page = await (await browser.newContext({ viewport: { width: 390, height: 844 }, hasTouch: true })).newPage();
    await page.goto(`${R}/balances`);
    const cell = page.getByRole("row").nth(1).getByRole("cell").filter({ hasText: "264" });
    await expect(cell.locator(":scope > *")).toHaveCount(1);
    await expect(cell.locator(":scope > *")).toHaveText(/^264\s*حبة$/);
  });
  test("the Khartoum storekeeper's previews show only his warehouse's rows (minor 16)", async ({ page }) => {
    for (const kind of ["count-differences", "write-offs"]) {
      await page.goto(`${R}/${kind}?as=store`);
      await expect(page.getByRole("table").first()).toBeVisible();
      await expect(page.getByRole("main").getByText(/^MAIN(-2)?$/)).toHaveCount(0);
    }
  });
  test("«صلاحياتك في المخزون» says granted or not granted for each permission (screenshot review)", async ({ page }) => {
    await page.goto("/design/settings/inventory?as=store");
    const mine = page.getByRole("region", { name: "صلاحياتك في المخزون" });
    await expect(mine.getByRole("term")).toHaveCount(12); // T003, the two voucher permissions (prepare, post), the delivery of sold goods (T012) and the receipt of purchases (T013)
    await expect(mine.getByRole("term").filter({ hasText: "تسليم البضاعة المبيعة" })).toHaveCount(1);
    await expect(mine.getByRole("term").filter({ hasText: "استلام المشتريات" })).toHaveCount(1);
    const status = (term: string) => mine.getByRole("term").filter({ hasText: new RegExp(`^${term}$`) }).locator("xpath=following-sibling::*[1]");
    await expect(status("الجرد")).toHaveText("ممنوحة");
    await expect(status("رؤية التكلفة")).toHaveText("غير ممنوحة");
  });
  test("on a phone, the «changed for your company» tag sits on the cell's line, beside the checkbox (minor 15)", async ({ browser }) => {
    const page = await (await browser.newContext({ viewport: { width: 390, height: 844 }, hasTouch: true })).newPage();
    await page.goto("/design/settings/inventory");
    const box = page.getByRole("checkbox", { name: "رؤية التكلفة — مدير فرع", exact: true });
    const tag = box.locator("xpath=ancestor::td[1]").getByText("معدّلة لشركتك");
    const [a, b] = [(await tag.boundingBox())!, (await box.boundingBox())!];
    expect(Math.abs((a.y + a.height / 2) - (b.y + b.height / 2))).toBeLessThan(8);
  });
});

test.describe("inventory settings (previews)", () => {
  test("the owner: the eight permissions by role, a changed one tagged, the negative-stock switch with its one-sentence effect", async ({ page }) => {
    await page.goto("/design/settings/inventory");
    await expect(page.getByRole("table", { name: "الصلاحيات حسب الدور" }).getByRole("row")).toHaveCount(9); // the header and eight permissions (the voucher reasons have their own tables)
    await expect(page.getByRole("checkbox", { name: "إدارة الأصناف — مدير فرع", exact: true })).toBeChecked();
    await expect(page.getByRole("checkbox", { name: /^تسليم البضاعة المبيعة — / })).toHaveCount(6); // every role but the owner
    await expect(page.getByRole("checkbox", { name: /^استلام المشتريات — / })).toHaveCount(6);
    await expect(page.getByRole("checkbox", { name: "رؤية التكلفة — محاسب", exact: true })).toBeEnabled();
    await expect(page.getByRole("checkbox", { name: "إدارة الأسعار — كاشير", exact: true })).toHaveCount(0);
    await expect(page.getByRole("switch", { name: "السماح بالرصيد السالب" })).toBeEnabled();
    await expect(page.getByText(/^عند إيقافه يُرفض كل صرف/)).toHaveCount(1);
  });
  test("another member: no roles table (the note), the switch disabled, his own permissions listed", async ({ page }) => {
    await page.goto("/design/settings/inventory?as=store");
    await expect(page.getByRole("note", { name: "الصلاحيات حسب الدور" })).toBeVisible();
    await expect(page.getByRole("checkbox")).toHaveCount(0);
    await expect(page.getByRole("switch", { name: "السماح بالرصيد السالب" })).toBeDisabled();
    await expect(page.getByRole("region", { name: "صلاحياتك في المخزون" }).getByRole("term").filter({ hasText: /^الجرد$/ })).toHaveCount(1);
  });
});

test.describe("shared components of 9c (gallery)", () => {
  test("m5-3: a parent that applies the change later does not bring the old date back while typing", async ({ page }) => {
    await page.goto("/design/components");
    const field = page.getByLabel("تاريخ بأب متأخر", { exact: true });
    await expect(field).toHaveValue("03/12/2026");
    await field.click();
    await field.press("End");
    await field.press("Backspace");
    // read at once, before the parent's late update (1 s): the field shows what was typed, not the old date
    expect(await field.inputValue()).toBe("03/12/202");
    await field.pressSequentially("5");
    await expect(field).toHaveValue("03/12/2025");
    await expect(page.getByText("القيمة عند الأب: 2025-12-03", { exact: true })).toBeVisible();
  });
});

// Owner's test, 27 Dec: a date filter bar with many fields cut the year in its date fields (.mz-date-filters).
for (const path of ["/design/inventory/reports/write-offs", "/design/inventory/slips/list"]) {
  test(`the whole date shows in the filter's date fields: ${path}`, async ({ page }) => {
    for (const width of [320, 390, 768, 1100, 1280, 1440]) {
      await page.setViewportSize({ width, height: 844 });
      await page.goto(path);
      const spare = await page.locator("input[name=from]:visible").evaluate(async (e: HTMLInputElement) => {
        await document.fonts.ready;
        const s = getComputedStyle(e), pen = document.createElement("canvas").getContext("2d")!;
        pen.font = `${s.fontWeight} ${s.fontSize} ${s.fontFamily}`;
        return e.clientWidth - parseFloat(s.paddingLeft) - parseFloat(s.paddingRight) - pen.measureText("28/08/2028").width;
      });
      expect(spare, `${width}px`).toBeGreaterThanOrEqual(2);
    }
  });
}
