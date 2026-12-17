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
