import { mkdirSync } from "node:fs";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";

// Screenshots for review, written to Playwright's output dir (never committed, never under .superpowers). Pages that need a session are captured
// from the /design previews, which render the real components with fabricated sample data.
const DIR = "test-results/screens";
const SIZES = { mobile: { width: 390, height: 844 }, desktop: { width: 1280, height: 800 } } as const;
const PAGES = [
  ["login", "/login"],
  ["signup", "/signup"],
  ["onboarding", "/design/onboarding"],
  ["dashboard", "/design/dashboard"],
  ["settings-members", "/design/members"],
  ["design-system", "/design"],
  // T010: the invitation page, one capture per screen (src/app/design/invite)
  ...["signup", "code", "code-again", "password", "two-step", "join", "join-password", "other", "member", "expired", "cancelled", "replaced", "accepted", "unknown", "missing"]
    .map((s) => [`invite-${s}`, `/design/invite?screen=${s}`] as const),
  // T002 accounting (owner review): chart with the add-account dialog open, journal editor unbalanced and balanced,
  // vouchers, the merchant's «دفعت مصروف» (under a stale dollar rate), trial balance by branch with the 3214 warning,
  // balance sheet, fiscal periods.
  ["accounts-add-dialog", "/design/accounts"],
  ["journal-unbalanced", "/design/journal"],
  ["journal-balanced", "/design/journal-balanced"],
  ["vouchers", "/design/vouchers"],
  ["voucher-form", "/design/vouchers?form=1"],
  ["expense", "/design/expense"],
  ["trial-balance-by-branch", "/design/trial-balance"],
  ["balance-sheet", "/design/balance-sheet"],
  ["periods", "/design/periods"],
  // T002 Task 8b: branch reconciliation and a by-branch balance sheet with the reclassified 1155 and the warning.
  ["interbranch", "/design/interbranch"],
  ["branch-balance-sheet", "/design/branch-balance-sheet"],
] as const;

// T002 follow-up B: opening balances in batches -- applying (batch 2 of 5), interrupted (resume, rows locked), the owner's
// undo dialog. Each capture waits for the state's own element. On a phone the viewport is captured (not the full page),
// so the fixed bottom navigation stays at the bottom instead of being stamped across the middle of a long page.
const OPENING_STATES = [
  ["opening-progress", "/design/opening?state=progress", (p: Page) => p.getByTestId("opening-progress")],
  ["opening-interrupted", "/design/opening?state=interrupted", (p: Page) => p.getByTestId("opening-interrupted")],
  ["opening-undo-dialog", "/design/opening?state=undo", (p: Page) => p.getByRole("dialog", { name: "تراجع عن الأرصدة الافتتاحية" })],
  // T002C: an unfinished import of the previous fiscal year blocks the screen (owner view)
  ["opening-previous-incomplete", "/design/opening?state=previous-incomplete", (p: Page) => p.getByTestId("opening-previous-incomplete")],
] as const;

for (const [size, viewport] of Object.entries(SIZES)) {
  for (const [name, path] of PAGES) {
    test(`screenshot ${name} ${size}`, async ({ page }) => {
      mkdirSync(DIR, { recursive: true });
      await page.setViewportSize(viewport);
      await page.goto(path);
      await page.evaluate(() => document.fonts.ready);
      await page.screenshot({ path: `${DIR}/${name}-${size}.png`, fullPage: true });
    });
  }
}

for (const [size, viewport] of Object.entries(SIZES)) {
  for (const [name, path, ready] of OPENING_STATES) {
    test(`screenshot ${name} ${size}`, async ({ page }) => {
      mkdirSync(DIR, { recursive: true });
      await page.setViewportSize(viewport);
      await page.goto(path);
      await expect(ready(page)).toBeVisible();
      await page.evaluate(() => document.fonts.ready);
      // phone, interrupted: start the view at the stop banner so the locked paste box and rows are in the picture
      if (size === "mobile" && name === "opening-interrupted") {
        await ready(page).evaluate((el) => window.scrollTo(0, el.getBoundingClientRect().top + window.scrollY - 24));
      }
      await page.screenshot({ path: `${DIR}/${name}-${size}.png`, fullPage: size !== "mobile" && name !== "opening-undo-dialog" });
    });
  }
}
