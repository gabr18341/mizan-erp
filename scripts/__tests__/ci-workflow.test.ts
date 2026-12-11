import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { parse } from "yaml";

const file = path.join(__dirname, "..", "..", ".github", "workflows", "ci.yml");
const text = fs.readFileSync(file, "utf8");
const wf = parse(text) as {
  permissions: Record<string, string>;
  concurrency: { group: string; "cancel-in-progress": boolean };
  jobs: Record<string, { name: string; steps: { uses?: string; run?: string; env?: Record<string, string> }[] }>;
};

describe(".github/workflows/ci.yml", () => {
  it("has exactly the jobs of TRD 06 §4 / brief Task 12, plus the marketing site and the T002 upgrade check", () => {
    expect(Object.keys(wf.jobs).sort()).toEqual(
      ["bundle-size", "db", "db-upgrade", "e2e", "landing", "lint-typecheck", "rpc-signatures", "types-drift", "unit"],
    );
    for (const [id, job] of Object.entries(wf.jobs)) expect(job.name).toBe(id);
  });

  it("is read-only and cancels superseded runs", () => {
    expect(wf.permissions).toEqual({ contents: "read" });
    expect(wf.concurrency["cancel-in-progress"]).toBe(true);
    expect(wf.concurrency.group).toContain("github.ref");
  });

  it("pins every action to a full commit SHA", () => {
    const uses = Object.values(wf.jobs).flatMap((j) => j.steps.map((s) => s.uses).filter((u): u is string => !!u));
    expect(uses.length).toBeGreaterThan(10);
    for (const u of uses) expect(u).toMatch(/^[\w.-]+\/[\w.-]+@[0-9a-f]{40}$/);
  });

  it("uses no secrets, no production values and no service role key", () => {
    expect(text).not.toMatch(/secrets\./i);
    expect(text).not.toMatch(/SUPABASE_ACCESS_TOKEN|service_role|SERVICE_ROLE|SECRET_KEY|uejknzetftaujpseeqew|VERCEL/);
  });

  // `supabase start` runs through scripts/ci/supabase-start.sh (retry on a busy port, unused services off).
  const START = /scripts\/ci\/supabase-start\.sh/;

  it("db job resets, bundles with --assume-applied and fails on 'not ok'", () => {
    const runs = wf.jobs.db.steps.map((s) => s.run ?? "").join("\n");
    expect(runs).toMatch(START);
    expect(runs.search(/supabase db reset/)).toBeGreaterThan(runs.search(START));
    expect(runs).toMatch(/db-test-bundle\.mjs --assume-applied/);
    expect(runs).toMatch(/ON_ERROR_STOP=1/);
    expect(runs).toMatch(/check-pgtap-output\.mjs/);
  });

  it("db-upgrade starts from the T001 migrations only, seeds, applies the rest, checks, re-runs the backfill", () => {
    const runs = wf.jobs["db-upgrade"].steps.map((s) => s.run ?? "").join("\n");
    const at = (re: RegExp) => runs.search(re);
    expect(at(/20261215/)).toBeGreaterThanOrEqual(0);
    expect(at(START)).toBeGreaterThan(at(/mv "\$f"/));
    expect(at(/seed-t001\.sql/)).toBeGreaterThan(at(START));
    expect(at(/assert\.sql/)).toBeGreaterThan(at(/seed-t001\.sql/));
    expect(runs).toMatch(/20261215000008_acc_backfill_existing_companies\.sql/);
    expect(runs).toMatch(/BEGIN BACKFILL T003-1/);
    expect(runs).toMatch(/20261218000001_inv_catalog\.sql/);
    // N5 (O37): the allow_negative_stock backfill is run a second time and must update no row
    expect(runs).toMatch(/BEGIN BACKFILL N5-1[\s\S]*20270113000001_inv_negative_stock_default\.sql[\s\S]*= "UPDATE 0"/);
    expect(runs).toMatch(/ON_ERROR_STOP=1/);
  });

  it("e2e job feeds the app only the URL and publishable key and requires Supabase", () => {
    const e2e = wf.jobs.e2e.steps;
    const status = e2e.find((s) => s.run?.includes("supabase status"))?.run ?? "";
    expect(status).toMatch(/NEXT_PUBLIC_SUPABASE_URL/);
    expect(status).toMatch(/NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY/);
    expect(status).not.toMatch(/SERVICE|SECRET/i);
    expect(e2e.find((s) => s.run === "pnpm e2e")?.env?.E2E_REQUIRE_SUPABASE).toBe("1");
  });

  it("e2e failures describe themselves: the github + json reporters on CI, and a failure step that names every failed test", () => {
    const steps = wf.jobs.e2e.steps as { name?: string; if?: string; run?: string }[];
    const play = steps.findIndex((s) => s.run === "pnpm e2e");
    const annotate = steps.findIndex((s) => s.name === "Annotate failed tests");
    expect(annotate).toBeGreaterThan(play);
    expect(steps[annotate].if).toBe("failure()");
    expect(steps[annotate].run).toBe("node scripts/annotate-playwright-failures.mjs test-results/results.json");
    const config = fs.readFileSync(path.join(__dirname, "..", "..", "playwright.config.ts"), "utf8");
    expect(config).toMatch(/process\.env\.CI \? \[\["list"\], \["github"\], \["json", \{ outputFile: "test-results\/results\.json" \}\]\] : \[\["list"\]\]/);
  });

  it("types-drift uploads the generated file on failure; rpc base guard fails closed", () => {
    const steps = wf.jobs["types-drift"].steps as { uses?: string; if?: string }[];
    expect(steps.some((s) => s.uses?.startsWith("actions/upload-artifact@") && s.if === "failure()")).toBe(true);
    const base = wf.jobs["rpc-signatures"].steps.find((s) => s.run?.includes("BASE_REF"))?.run ?? "";
    expect(base).toMatch(/set -euo pipefail/);
    expect(base).toMatch(/git rev-parse --verify/);
    expect(base).not.toMatch(/\|\| true/);
  });

  it("landing job installs from its own lockfile, lints, typechecks and builds marketing/landing", () => {
    const job = wf.jobs.landing as (typeof wf.jobs)[string] & { defaults?: { run?: { "working-directory"?: string } } };
    expect(job.defaults?.run?.["working-directory"]).toBe("marketing/landing");
    const runs = job.steps.map((s) => s.run).filter(Boolean);
    expect(runs).toEqual(["npm ci", "npm run lint", "npm run typecheck", "npm run build"]);
  });

  it("bundle-size job enforces the 200 KB merchant budget", () => {
    const runs = wf.jobs["bundle-size"].steps.map((s) => s.run ?? "").join("\n");
    expect(runs).toMatch(/check-bundle-size\.mjs --budget-kb 200/);
  });
});
