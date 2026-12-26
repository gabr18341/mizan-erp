import { mkdirSync } from "node:fs";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { clickHydrated } from "./hydration";
import { selectField } from "./search-select";
import { notices } from "./notice";

// The warehouses screen (inventory section) from its /design preview: real components, fabricated data, no database.
// Screenshots go to WAREHOUSES_SHOTS_DIR when set (never committed), else to Playwright's output dir.
const P = "/design/inventory/warehouses";
const MAIN = "11111111-1111-4111-8111-111111111111"; // the sample shell's branches
const KH = "22222222-2222-4222-8222-222222222222";
const DIR = process.env.WAREHOUSES_SHOTS_DIR ?? "test-results/warehouses";
const SIZES = { desktop: { width: 1280, height: 800 }, mobile: { width: 390, height: 844 } } as const;

const noSideScroll = (page: Page) => page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth);
const MAKE_DEFAULT = /^اجعله افتراضياً للبيع/;

test.describe("warehouses: list", () => {
  test("grouped by branch, with the default badge, the stopped state and no transit warehouse", async ({ page }) => {
    await page.goto(P);
    await expect(page.getByRole("heading", { level: 1, name: "المخازن" })).toBeVisible();
    const main = page.getByTestId(`branch-${MAIN}`);
    const kh = page.getByTestId(`branch-${KH}`);
    await expect(main.getByRole("heading", { name: "الفرع الرئيسي" })).toBeVisible();
    await expect(kh.getByRole("heading", { name: "فرع الخرطوم" })).toBeVisible();
    await expect(main.getByTestId("warehouse-MAIN")).toContainText("افتراضي للبيع");
    await expect(main.getByTestId("warehouse-BACK")).not.toContainText("افتراضي للبيع");
    await expect(main.getByTestId("warehouse-OLD1")).toContainText("موقوف");
    await expect(kh.getByTestId("warehouse-KH")).toContainText("افتراضي للبيع");
    await expect(page.getByText("TRANSIT")).toHaveCount(0);
    // the owner sees the controls: add, edit, make default (not on the default or a stopped one), stop / restart
    await expect(page.getByRole("button", { name: "إضافة مخزن" }).first()).toBeVisible();
    await expect(main.getByTestId("warehouse-BACK").getByRole("button", { name: MAKE_DEFAULT })).toBeVisible();
    await expect(main.getByTestId("warehouse-MAIN").getByRole("button", { name: MAKE_DEFAULT })).toHaveCount(0);
    await expect(main.getByTestId("warehouse-OLD1").getByRole("button", { name: MAKE_DEFAULT })).toHaveCount(0);
    await expect(main.getByTestId("warehouse-OLD1").getByRole("button", { name: /^أعد التفعيل/ })).toBeVisible();
  });

  test("a member without settings.manage reads the list and has no add, edit, stop or default controls", async ({ page }) => {
    await page.goto(`${P}?as=store`);
    await expect(page.getByTestId("warehouse-KH")).toBeVisible();
    await expect(page.getByTestId("warehouse-MAIN")).toHaveCount(0); // a branch he does not cover is not listed
    await expect(page.getByText("يضيفها ويعدّلها من يملك صلاحية الإعدادات")).toBeVisible();
    for (const name of ["إضافة مخزن", /^عدّل/, /^أوقف/, MAKE_DEFAULT]) await expect(page.getByRole("button", { name })).toHaveCount(0);
  });

  test("the shell's current branch (R42) narrows the list and starts a new warehouse in that branch", async ({ page }) => {
    await page.goto(`${P}?branch=${KH}`);
    await expect(page.getByTestId("warehouse-KH")).toBeVisible();
    await expect(page.getByTestId("warehouse-MAIN")).toHaveCount(0);
    // the page says it is narrowed, with the way to all of them
    await expect(page.getByTestId("branch-note")).toHaveText("يُعرض هنا ما يخص فرع الخرطوم فقط.");
    await expect(page.getByRole("link", { name: "اعرض كل الفروع" })).toHaveAttribute("href", P);
    await clickHydrated(page.getByRole("button", { name: "إضافة مخزن" }).first());
    // the searchable branch field shows the name of KH (فرع الخرطوم)
    await expect(selectField(page.getByRole("dialog"), "الفرع")).toHaveValue("فرع الخرطوم");
  });

  test("no warehouses: the page invites adding one", async ({ page }) => {
    await page.goto(`${P}?empty=1`);
    await expect(page.getByText("لا مخازن بعد — أضف مخزنك الأول")).toBeVisible();
    await expect(page.getByRole("button", { name: "إضافة مخزن" })).toHaveCount(1); // one button: the empty state's (M1)
  });
});

test.describe("warehouses: add and edit", () => {
  test("the add form asks for what the RPC needs, says what is missing, and refuses a malformed code before sending", async ({ page }) => {
    await page.goto(P);
    await clickHydrated(page.getByRole("button", { name: "إضافة مخزن" }).first());
    const dialog = page.getByRole("dialog", { name: "مخزن جديد" });
    // the branch is a searchable select: its list carries the same name, so it is reached by its role
    await expect(selectField(dialog, "الفرع")).toBeVisible();
    for (const label of ["الرمز", "الاسم بالعربية", "الاسم بالإنجليزية (اختياري)", "المخزن الافتراضي للبيع في هذا الفرع", "المخزن نشط"]) {
      await expect(dialog.getByLabel(label, { exact: true })).toBeVisible();
    }
    await expect(dialog.getByLabel("المخزن نشط")).toBeChecked();
    await expect(dialog.getByLabel("المخزن الافتراضي للبيع في هذا الفرع")).not.toBeChecked();
    await dialog.getByRole("button", { name: "احفظ" }).click();
    await expect(dialog.getByText("هذا الحقل مطلوب")).toHaveCount(2); // the code and the Arabic name (the branch starts on the current one)
    await dialog.getByLabel("الرمز").fill("bad code");
    await dialog.getByLabel("الاسم بالعربية").fill("مخزن جديد");
    await dialog.getByRole("button", { name: "احفظ" }).click();
    await expect(dialog.getByText("الرمز حروف لاتينية وأرقام وشرطة فقط، حتى 20 خانة")).toBeVisible();
  });

  test("a valid form goes to the server action; without a session the refusal is shown in Arabic and the dialog stays open", async ({ page }) => {
    await page.goto(P);
    await clickHydrated(page.getByRole("button", { name: "إضافة مخزن" }).first());
    const dialog = page.getByRole("dialog", { name: "مخزن جديد" });
    await dialog.getByLabel("الرمز").fill("KH2");
    await dialog.getByLabel("الاسم بالعربية").fill("مخزن الخرطوم الثاني");
    await dialog.getByRole("button", { name: "احفظ" }).click();
    await expect(dialog.getByText("سجّل دخولك ثم أعد المحاولة")).toBeVisible();
    await expect(dialog).toBeVisible();
  });

  test("editing shows the branch as fixed and fills the fields", async ({ page }) => {
    await page.goto(`${P}?editing=BACK`);
    const dialog = page.getByRole("dialog", { name: "تعديل المخزن" });
    await expect(dialog.getByText("لا يتغيّر فرع المخزن بعد إنشائه")).toBeVisible();
    await expect(selectField(dialog, "الفرع")).toHaveCount(0);
    await expect(dialog.getByLabel("الرمز")).toHaveValue("BACK");
    await expect(dialog.getByLabel("الاسم بالعربية")).toHaveValue("مخزن الخلف");
  });

  test("the RPC's refusals read as sentences: duplicate code, stopped default (dialog), stopped default (row action)", async ({ page }) => {
    await page.goto(`${P}?editing=BACK&error=duplicate`);
    const dialog = page.getByRole("dialog", { name: "تعديل المخزن" });
    await expect(dialog.getByText("هذا الرمز مستخدم لمخزن آخر في شركتك — اختر رمزاً غيره")).toHaveCount(2); // the banner and the field
    await page.goto(`${P}?editing=MAIN&error=inactive`);
    await expect(page.getByRole("dialog").getByText(/لا يُوقَف المخزن الافتراضي للبيع/)).toBeVisible();
    await expect(page.getByRole("dialog").getByText(/المخزن الموقوف لا يكون افتراضياً للبيع/)).toBeVisible();
    await page.goto(`${P}?error=row`);
    await expect(notices(page, "error").filter({ hasText: "لا يُوقَف المخزن الافتراضي للبيع" })).toBeVisible();
  });
});

test.describe("warehouses: stop refusals and the edit dialog fixes", () => {
  test("stopping a warehouse that holds stock: the sentence says what to do, as plain Arabic", async ({ page }) => {
    await page.goto(`${P}?error=stock`);
    const alert = notices(page, "error").filter({ hasText: "رصيد أصناف" });
    await expect(alert).toContainText("انقل الرصيد بتحويل أو صحّحه بجرد ثم أوقفه");
    await expect(alert).not.toContainText("has_stock");
  });

  test("stopping a warehouse with open documents lists the documents", async ({ page }) => {
    await page.goto(`${P}?error=docs`);
    await expect(notices(page, "error").filter({ hasText: "مستندات مفتوحة" })).toContainText("TRF-MAIN-0007, ADJ-MAIN-0012");
  });

  test("a stale refusal is cleared when the person starts another action (M2)", async ({ page }) => {
    await page.goto(`${P}?error=stock`);
    const alert = notices(page, "error").filter({ hasText: "رصيد أصناف" });
    await expect(alert).toBeVisible();
    await clickHydrated(page.getByTestId("warehouse-BACK").getByRole("button", { name: /^عدّل/ }));
    await expect(page.getByRole("dialog", { name: "تعديل المخزن" })).toBeVisible();
    await expect(alert).toHaveCount(0);
  });

  test("the edit dialog warns near the default checkbox, and un-ticking the default shows the server's sentence on it", async ({ page }) => {
    await page.goto(`${P}?editing=MAIN&error=required`);
    const dialog = page.getByRole("dialog", { name: "تعديل المخزن" });
    await expect(dialog.getByText(/هذا هو المخزن الافتراضي للبيع في فرعه/)).toBeVisible();
    await expect(dialog.getByRole("alert").first()).toBeVisible();
  });

  test("the warning is not shown for a warehouse that is not the default", async ({ page }) => {
    await page.goto(`${P}?editing=BACK`);
    await expect(page.getByRole("dialog").getByText(/هذا هو المخزن الافتراضي للبيع في فرعه/)).toHaveCount(0);
  });

  test("saving an edit with nothing changed just closes the dialog (M3)", async ({ page }) => {
    await page.goto(`${P}?editing=BACK`);
    const dialog = page.getByRole("dialog", { name: "تعديل المخزن" });
    await clickHydrated(dialog.getByRole("button", { name: "احفظ" }));
    await expect(dialog).toHaveCount(0);
    await expect(page.getByText("سجّل دخولك ثم أعد المحاولة")).toHaveCount(0);
  });
});

test.describe("warehouses: widths", () => {
  test("390px: the list and the dialog do not scroll sideways", async ({ page }) => {
    await page.setViewportSize(SIZES.mobile);
    await page.goto(P);
    await expect(page.getByTestId("warehouse-BACK")).toBeVisible();
    expect(await noSideScroll(page)).toBe(true);
    await clickHydrated(page.getByRole("button", { name: "إضافة مخزن" }).first());
    await expect(page.getByRole("dialog")).toBeVisible();
    expect(await noSideScroll(page)).toBe(true);
  });
});

// Screenshots for review: the list, the add form and error states, at 390px and 1280px.
test.describe("warehouses: screenshots", () => {
  const SHOTS: [string, string][] = [
    ["01-list", P],
    ["02-add-form", `${P}?adding=1`],
    ["03-error-duplicate-code", `${P}?editing=BACK&error=duplicate`],
    ["04-error-stop-default", `${P}?error=row`],
    ["05-read-only-member", `${P}?as=store`],
    ["06-empty", `${P}?empty=1`],
  ];
  for (const [size, viewport] of Object.entries(SIZES)) {
    for (const [name, url] of SHOTS) {
      test(`${name} @${size}`, async ({ page }) => {
        mkdirSync(DIR, { recursive: true });
        await page.setViewportSize(viewport);
        await page.goto(url);
        await expect(page.getByRole("heading", { level: 1, name: "المخازن" })).toBeVisible();
        await page.waitForTimeout(300);
        await page.screenshot({ path: `${DIR}/${name}-${size}.png` });
      });
    }
  }
});
