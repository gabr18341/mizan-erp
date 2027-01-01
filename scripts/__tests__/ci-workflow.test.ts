import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { parse } from "yaml";

const file = path.join(__dirname, "..", "..", ".github", "workflows", "ci.yml");
const text = fs.readFileSync(file, "utf8");
const wf = parse(text) as {
  permissions: Record<string, string>;
  concurrency: { group: string; "cancel-in-progress": boolean };
  jobs: Record<string, {
    name: string; needs?: string | string[]; if?: string; strategy?: { "fail-fast"?: boolean; matrix?: { shard?: number[] } };
    steps: { uses?: string; run?: string; env?: Record<string, string> }[];
  }>;
};

describe(".github/workflows/ci.yml", () => {
  it("has exactly the jobs of TRD 06 §4 / brief Task 12, plus the marketing site and the T002 upgrade check (and, T005 13b, the path filter, the e2e shards and the summary; T010, the invitation with e-mail confirmation on)", () => {
    expect(Object.keys(wf.jobs).sort()).toEqual(
      ["bundle-size", "changes", "ci-ok", "db", "db-concurrency", "db-upgrade", "e2e", "e2e-invite", "e2e-shard", "landing", "lint-typecheck", "rpc-signatures", "types-drift", "unit"],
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
    // owner/repo[/sub-action]@<40-hex commit>: actions/cache/restore and /save are sub-actions of the same pinned commit (fix round 1)
    for (const u of uses) expect(u).toMatch(/^[\w.-]+\/[\w.-]+(\/[\w.-]+)?@[0-9a-f]{40}$/);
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

  it("db-upgrade posts 300 purchases on the database before T013 and on the one after it, and compares", () => {
    const runs = wf.jobs["db-upgrade"].steps.map((s) => s.run ?? "").join("\n");
    const compare = (when: string) => runs.search(new RegExp(`COMPARE_SQL=db-purchase-compare\\.sql COMPARE_GROUP=purchases_returns bash scripts/db-immediate-compare\\.sh ${when}\\b`));
    // before: inside the loop that applies the files, ahead of T013's first one; after: when all are applied
    expect(runs).toMatch(/== 20270130000001_\* \]\]; then\n\s+BASE_DB_URL=.*db-immediate-compare\.sh base\n\s+fi\n\s+echo "applying/);
    expect(compare("base")).toBeGreaterThan(0);
    expect(compare("new")).toBeGreaterThan(runs.search(/-1 -f "\$f"/));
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
    const e2e = wf.jobs["e2e-shard"].steps;
    const status = e2e.find((s) => s.run?.includes("supabase status"))?.run ?? "";
    expect(status).toMatch(/NEXT_PUBLIC_SUPABASE_URL/);
    expect(status).toMatch(/NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY/);
    expect(status).not.toMatch(/SERVICE|SECRET/i);
    expect(e2e.find((s) => s.run === "pnpm e2e")?.env?.E2E_REQUIRE_SUPABASE).toBe("1");
  });

  it("the invitation runs with e-mail confirmation on, nothing skipped, and without a secret (T010)", () => {
    const steps = wf.jobs["e2e-invite"].steps;
    const at = (rx: RegExp) => steps.findIndex((s) => rx.test(s.run ?? ""));
    expect(at(/enable_confirmations = true/)).toBeGreaterThanOrEqual(0);
    expect(at(/supabase-start\.sh/)).toBeGreaterThan(at(/enable_confirmations = true/));
    const run = steps.find((s) => s.run === "pnpm e2e e2e/invite.spec.ts");
    expect(run?.env).toMatchObject({ E2E_INVITE: "1", RESEND_BASE_URL: "http://127.0.0.1:54398" });
    expect(text).not.toMatch(/secrets\.|SERVICE_ROLE/);
  });

  it("e2e failures describe themselves: the github + json reporters on CI, and a failure step that names every failed test", () => {
    const steps = wf.jobs["e2e-shard"].steps as { name?: string; if?: string; run?: string }[];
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

  it("perf (T005 13, controller ruling) is a manual workflow of its own: never on push or pull_request, not needed by ci-ok", () => {
    const pf = parse(fs.readFileSync(path.join(__dirname, "..", "..", ".github", "workflows", "perf.yml"), "utf8")) as {
      on: Record<string, unknown>; permissions: Record<string, string>;
      jobs: Record<string, { steps: { uses?: string; run?: string; env?: Record<string, string> }[] }>;
    };
    expect(Object.keys(pf.on)).toEqual(["workflow_dispatch"]);
    expect(pf.permissions).toEqual({ contents: "read" });
    expect(Object.keys(wf.jobs)).not.toContain("perf");
    expect(wf.jobs["ci-ok"].needs as string[]).not.toContain("perf");
    const steps = pf.jobs.perf.steps;
    for (const u of steps.map((s) => s.uses).filter((u): u is string => !!u)) expect(u).toMatch(/^[\w.-]+\/[\w.-]+(\/[\w.-]+)?@[0-9a-f]{40}$/);
    const runs = steps.map((s) => s.run ?? "").join("\n");
    expect(runs.search(/supabase db reset/)).toBeGreaterThan(runs.search(START));
    expect(runs.search(/supabase\/perf\/seed_large\.sql/)).toBeGreaterThan(runs.search(/supabase db reset/));
    expect(runs).toMatch(/ON_ERROR_STOP=1/);
    const check = steps.find((s) => s.run?.includes("scripts/perf-check.ts"));
    expect(check?.env?.PERF_DB_URL).toMatch(/^postgresql:\/\/[a-z_]+:postgres@127\.0\.0\.1:54322\/postgres$/);
  });

  it("the per-PR performance guard is pgTAP perf_t005, run by the db job with every other test directory", () => {
    expect(fs.existsSync(path.join(__dirname, "..", "..", "supabase", "tests", "perf_t005", "perf_t005.test.sql"))).toBe(true);
    expect(wf.jobs.db.steps.map((s) => s.run ?? "").join("\n")).toMatch(/db-test-bundle\.mjs --assume-applied --split-dir/);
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
    expect(runs).toMatch(/pnpm build[^]*check-compiled-messages\.mjs/);
  });

  // T005 Task 13b part D: path filters, e2e shards, one summary check
  describe("speed without weakening a guard", () => {
    const GROUP: Record<string, string> = {
      "lint-typecheck": "app", unit: "app", "e2e-shard": "app", "e2e-invite": "app", "bundle-size": "app",
      db: "db", "db-concurrency": "db", "db-upgrade": "db", "types-drift": "db", "rpc-signatures": "db", landing: "landing",
    };

    it("every filtered job needs `changes` and runs unless its group is exactly 'false' (a failed filter runs everything)", () => {
      for (const [job, group] of Object.entries(GROUP)) {
        expect(wf.jobs[job].needs, job).toBe("changes");
        expect(wf.jobs[job].if, job).toBe(`\${{ !cancelled() && needs.changes.outputs.${group} != 'false' }}`);
      }
      const filter = wf.jobs.changes.steps.find((s) => s.run?.includes("changes.mjs"));
      expect(filter?.env?.EVENT).toBe("${{ github.event_name }}");
    });

    it("e2e runs in 4 shards that do not cancel each other, and `e2e` (the required name) passes only if they all passed or were filtered out", () => {
      expect(wf.jobs["e2e-shard"].strategy?.matrix?.shard).toEqual([1, 2, 3, 4]);
      expect(wf.jobs["e2e-shard"].strategy?.["fail-fast"]).toBe(false);
      expect(wf.jobs["e2e-shard"].steps.find((s) => s.run === "pnpm e2e")?.env?.E2E_SHARD).toBe("${{ matrix.shard }}/4");
      expect(wf.jobs.e2e.needs).toEqual(["changes", "e2e-shard"]);
      // fix round 1: always(), so a cancelled run fails the required check instead of skipping it (skipped = passed for GitHub)
      expect(wf.jobs.e2e.if).toBe("${{ always() }}");
      const run = wf.jobs.e2e.steps.map((s) => s.run ?? "").join("\n");
      expect(run).toMatch(/\[ "\$SHARDS" != "success" \].*exit 1/);
      expect(run).toMatch(/\[ "\$SHARDS" = "failure" \] \|\| \[ "\$SHARDS" = "cancelled" \].*exit 1/);
      expect(run).toMatch(/\[ "\$APP" = "false" \] && \[ "\$SHARDS" = "skipped" \]/);
      const config = fs.readFileSync(path.join(__dirname, "..", "..", "playwright.config.ts"), "utf8");
      expect(config).toMatch(/process\.env\.E2E_SHARD/);
    });

    it("ci-ok needs every other job and fails on any failure or cancellation", () => {
      const others = Object.keys(wf.jobs).filter((j) => j !== "ci-ok").sort();
      expect([...(wf.jobs["ci-ok"].needs as string[])].sort()).toEqual(others);
      expect(wf.jobs["ci-ok"].if).toBe("${{ always() }}");
      const run = wf.jobs["ci-ok"].steps.map((s) => s.run ?? "").join("\n");
      expect(run).toMatch(/"failure" or \.value\.result == "cancelled"/);
    });

    it("Next's build cache: the shards only restore it; bundle-size alone saves, one key per OS and lockfile (no per-commit entries)", () => {
      const steps = (job: string) => wf.jobs[job].steps as { uses?: string; with?: { key?: string } }[];
      const KEY = "next-cache-${{ runner.os }}-${{ hashFiles('pnpm-lock.yaml') }}";
      for (const job of Object.keys(wf.jobs)) {
        const saves = steps(job).filter((s) => /^actions\/cache(\/save)?@/.test(s.uses ?? ""));
        expect(saves.length, job).toBe(job === "bundle-size" ? 1 : 0);
      }
      expect(steps("e2e-shard").find((s) => s.uses?.startsWith("actions/cache/restore@"))?.with?.key).toBe(KEY);
      expect(steps("bundle-size").find((s) => s.uses?.startsWith("actions/cache/save@"))?.with?.key).toBe(KEY);
    });

    it("the Supabase start retry script is kept wherever a stack starts", () => {
      for (const job of ["db", "db-concurrency", "db-upgrade", "types-drift", "rpc-signatures", "e2e-shard", "e2e-invite"]) {
        expect(wf.jobs[job].steps.some((s) => s.run?.includes("scripts/ci/supabase-start.sh")), job).toBe(true);
      }
    });
  });
});
