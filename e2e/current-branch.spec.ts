import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { selectField } from "./search-select";

// Ruling R42 (T003 Task 9b prerequisite): the current branch is one value owned by the shell and carried in ?branch=. The shell is
// LIVE on accounting and platform pages, so the default (no parameter) must look and behave exactly as before.
const B1 = "11111111-1111-4111-8111-111111111111"; // الفرع الرئيسي (sample shell)
const B2 = "22222222-2222-4222-8222-222222222222"; // فرع الخرطوم
// the report form's branch: a searchable select, whose hidden input carries the id the form sends
const reportBranch = (page: Page) => page.locator('form input[type="hidden"][name="branch"]');

test.describe("current branch in the shell (R42)", () => {
  test("no parameter: the switcher shows all branches and the URL is untouched; choosing a branch writes ?branch= and nav links carry it", async ({ page }) => {
    await page.goto("/design/trial-balance");
    const sw = page.locator("#branch-switcher");
    await expect(sw).toHaveValue("all");
    await expect(page).toHaveURL(/\/design\/trial-balance$/);
    const inventoryLink = page.getByRole("navigation", { name: "التنقل الرئيسي" }).getByRole("link", { name: "المخزون" });
    await expect(inventoryLink).toHaveAttribute("href", /\/inventory$/);

    await sw.selectOption(B2);
    await expect(page).toHaveURL(new RegExp(`/design/trial-balance\\?branch=${B2}$`));
    await expect(sw).toHaveValue(B2);
    await expect(inventoryLink).toHaveAttribute("href", new RegExp(`/inventory\\?branch=${B2}$`));

    await page.reload();
    await expect(page.locator("#branch-switcher")).toHaveValue(B2);

    await page.locator("#branch-switcher").selectOption("all");
    await expect(page).toHaveURL(/\/design\/trial-balance$/);
    await expect(inventoryLink).toHaveAttribute("href", /\/inventory$/);
  });

  test("the switcher keeps every other parameter of the page", async ({ page }) => {
    await page.goto("/design/inventory/labels?layout=roll-50x30");
    await page.locator("#branch-switcher").selectOption(B1);
    await expect(page).toHaveURL(new RegExp(`\\?layout=roll-50x30&branch=${B1}$`));
  });

  test("an unknown branch id in the URL is ignored (shows the default), never trusted", async ({ page }) => {
    await page.goto("/design/trial-balance?branch=44444444-4444-4444-8444-444444444444");
    await expect(page.locator("#branch-switcher")).toHaveValue("all");
  });

  test("the labels page's branch defaults to the shell's current branch", async ({ page }) => {
    await page.goto(`/design/inventory/labels?branch=${B2}`);
    await expect(page.locator("#branch-switcher")).toHaveValue(B2);
    // a searchable select shows the branch's name (its id is in its state)
    await expect(selectField(page.getByRole("main"), "الفرع")).toHaveValue("فرع الخرطوم");
    await page.goto("/design/inventory/labels");
    await expect(selectField(page.getByRole("main"), "الفرع")).toHaveValue("الفرع الرئيسي");
  });
});

// The lists of documents follow the same branch, and say so (previews: the queries are proved in src/lib/branch/__tests__).
test.describe("a list narrowed to the current branch says so", () => {
  const note = (page: Page) => page.getByTestId("branch-note");
  test("no branch: no line. A branch: its line, and the way to all of them keeps the page's other filters; the switcher does the same", async ({ page }) => {
    await page.goto("/design/inventory/stock/transfers");
    await expect(page.getByRole("link", { name: "TRF-MAIN-14" })).toBeVisible(); // the rows are there before they are counted
    const all = await page.getByRole("main").getByRole("row").count();
    await expect(note(page)).toHaveCount(0);
    await page.goto(`/design/vouchers?form=0&branch=${B2}`);
    await expect(note(page)).toHaveText("يُعرض هنا ما يخص فرع الخرطوم فقط.");
    await page.getByRole("link", { name: "اعرض كل الفروع" }).click();
    await expect(page).toHaveURL(/\/design\/vouchers\?form=0$/);
    await expect(note(page)).toHaveCount(0);
    await expect(page.locator("#branch-switcher")).toHaveValue("all");
    await page.goto(`/design/inventory/stock/transfers?branch=${B2}`);
    await expect(note(page)).toBeVisible();
    await page.locator("#branch-switcher").selectOption("all");
    await expect(note(page)).toHaveCount(0);
    await expect(page.getByRole("main").getByRole("row")).toHaveCount(all);
  });
  test("nothing in the branch: the page names it and offers the search in all; a warehouse of the branch does not go along", async ({ page }) => {
    await page.goto(`/design/inventory/stock/issue-vouchers?empty=1&tab=posted&warehouse=x&branch=${B2}`);
    await expect(page.getByTestId("branch-empty")).toContainText("فرع الخرطوم");
    await expect(page.getByRole("link", { name: "ابحث في كل الفروع" })).toHaveAttribute("href", "/design/inventory/stock/issue-vouchers?empty=1&tab=posted");
  });
  test("a member of one branch sees no such line, whatever the URL says", async ({ page }) => {
    await page.goto(`/design/inventory/warehouses?as=store&branch=${B2}`);
    await expect(page.getByTestId("warehouse-KH")).toBeVisible();
    await expect(note(page)).toHaveCount(0);
  });
});

// Ruling R44: a report narrowed by the shell's branch shows that branch in its own filter, so «اعرض» does not widen it again.
test.describe("report filter follows the current branch (R44)", () => {
  test("no parameter: the filter says all branches; choosing a branch in the shell shows it in the filter; back to all", async ({ page }) => {
    await page.goto("/design/report-branch");
    await expect(reportBranch(page)).toHaveValue("");
    await page.locator("#branch-switcher").selectOption(B2);
    await expect(page).toHaveURL(new RegExp(`branch=${B2}`));
    await expect(reportBranch(page)).toHaveValue(B2);
    await page.locator("#branch-switcher").selectOption("all");
    await expect(reportBranch(page)).toHaveValue("");
  });
  test("a filter changed in the form is not undone by the shell (the form is the person's until submitted)", async ({ page }) => {
    await page.goto(`/design/report-branch?branch=${B1}`);
    await expect(reportBranch(page)).toHaveValue(B1);
    await expect(page.locator("#branch-switcher")).toHaveValue(B1);
  });
});

// PR #61: the menu is translated in the browser, from the texts the page sends; one that is not sent shows as its key (settings.audit.title)
for (const [locale, menu, audit] of [["ar", "التنقل الرئيسي", "سجل التدقيق"], ["en", "Main navigation", "Audit log"]] as const) {
  test(`the owner's menu shows words, no message key (${locale})`, async ({ page, context, baseURL }) => {
    await context.addCookies([{ name: "mizan_locale", value: locale, url: baseURL! }]);
    await page.goto("/design/dashboard");
    const nav = page.getByRole("navigation", { name: menu });
    await expect(nav.locator("a", { hasText: audit })).toHaveCount(1); // its section is closed here
    await expect(nav).not.toContainText(/[a-z]+\.[a-z]+/i);
  });
}
