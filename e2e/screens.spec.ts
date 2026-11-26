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
