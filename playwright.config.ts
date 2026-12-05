import { existsSync } from "node:fs";
import { defineConfig, devices } from "@playwright/test";

// Next loads .env.local for the app server; the test runner needs the same public vars (Supabase URL/key)
// for its reachability check. Values already in the environment (CI) win.
if (existsSync(".env.local")) process.loadEnvFile(".env.local");

const PORT = 3100;

// The Playwright browser CDN is not reachable here; the installed Google Chrome is used (channel "chrome").
// Never run `playwright install`.
export default defineConfig({
  testDir: "e2e",
  fullyParallel: false,
  workers: 1,
  timeout: 60_000,
  // On CI every failed test is also an annotation (the `github` reporter: file, line, title, first error lines; GitHub caps it at 10) and a JSON
  // report is written for scripts/annotate-playwright-failures.mjs, which names ALL failed tests in the job's annotations.
  reporter: process.env.CI ? [["list"], ["github"], ["json", { outputFile: "test-results/results.json" }]] : [["list"]],
  use: {
    baseURL: `http://localhost:${PORT}`,
    trace: "retain-on-failure",
  },
  projects: [{ name: "chrome", use: { ...devices["Desktop Chrome"], channel: "chrome" } }],
  webServer: {
    // Production build, against the dev Supabase project through the two public env vars (.env.local).
    command: `pnpm build && pnpm start --port ${PORT}`,
    url: `http://localhost:${PORT}/login`,
    timeout: 240_000,
    // Never reuse a server: one started without MIZAN_DESIGN_PREVIEW would 404 the /design previews.
    reuseExistingServer: false,
    // Enables the sample-data /design previews used by the RTL and screenshot specs.
    env: { MIZAN_DESIGN_PREVIEW: "1", NEXT_PUBLIC_SIGNUP_OPEN: "1", MIZAN_E2E_OPENING_BATCH_SIZE: "2" }, // e2e covers the open sign-up form
  },
});
