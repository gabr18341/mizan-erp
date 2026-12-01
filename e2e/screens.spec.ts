import { mkdirSync } from "node:fs";
import { test } from "@playwright/test";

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
  // T002 follow-up B: opening balances in batches -- applying (batch 2 of 5), interrupted (resume), the owner's undo dialog.
  ["opening-progress", "/design/opening?state=progress"],
  ["opening-interrupted", "/design/opening?state=interrupted"],
  ["opening-undo-dialog", "/design/opening?state=undo"],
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
