import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { test } from "node:test";
import { changedFiles, classify } from "../ci/changes.mjs";

// T005 Task 13b part D: the CI path filter.
const none = { app: false, db: false, landing: false };
const all = { app: true, db: true, landing: true };

test("docs-only changes run nothing heavy", () => {
  assert.deepEqual(classify(["docs/ops/security.md", "README.md", ".superpowers/sdd/plan-T005/x.md", ".superpowers/x.json", "src/notes.md"]), none);
});

test("a data file under docs/ is not docs: the chart of accounts CSV runs its drift guard (unit) and the database jobs (fix round 1)", () => {
  assert.deepEqual(classify(["docs/accounting/chart-of-accounts.csv"]), { ...none, app: true, db: true });
  assert.deepEqual(classify(["docs/brand/mizan-logo.svg", "docs/a.md"]), { ...none, app: true, db: true });
});

test("a rename lists both sides: moving app code into docs/ is not a docs-only change (--no-renames, fix round 1)", () => {
  const dir = mkdtempSync(path.join(tmpdir(), "ci-changes-"));
  const git = (...args) => execFileSync("git", ["-c", "user.email=t@t.test", "-c", "user.name=t", ...args], { cwd: dir, encoding: "utf8" }).trim();
  try {
    git("init", "-q");
    mkdirSync(path.join(dir, "src"));
    writeFileSync(path.join(dir, "src", "x.ts"), "export const a = 1;\n".repeat(20));
    git("add", "."); git("commit", "-q", "-m", "base");
    const base = git("rev-parse", "HEAD");
    mkdirSync(path.join(dir, "docs"));
    git("mv", "src/x.ts", "docs/x.md"); git("commit", "-q", "-m", "move");
    const files = changedFiles(base, git("rev-parse", "HEAD"), dir);
    assert.deepEqual([...files].sort(), ["docs/x.md", "src/x.ts"]);
    assert.equal(classify(files).app, true);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("landing-only changes run only the landing job", () => {
  assert.deepEqual(classify(["marketing/landing/app/page.tsx", "marketing/landing/README.md"]), { ...none, landing: true });
});

test("an app change runs the app jobs, not the database ones", () => {
  assert.deepEqual(classify(["src/proxy.ts", "docs/x.md"]), { ...none, app: true });
  assert.deepEqual(classify(["e2e/two-step.spec.ts"]), { ...none, app: true });
});

test("supabase, scripts, the generated types or the dependencies run the database jobs too", () => {
  for (const f of ["supabase/migrations/x.sql", "supabase/tests/a/b.test.sql", "supabase/config.toml", "scripts/check-rpc-signatures.ts",
    "src/types/database.ts", "package.json", "pnpm-lock.yaml"]) {
    assert.deepEqual(classify([f]), { ...none, app: true, db: true }, f);
  }
});

test("the workflow or the CI scripts changed, or nothing to compare: everything runs", () => {
  assert.deepEqual(classify([".github/workflows/ci.yml"]), all);
  assert.deepEqual(classify(["docs/a.md", "scripts/ci/supabase-start.sh"]), all);
  assert.deepEqual(classify([]), all);
});
