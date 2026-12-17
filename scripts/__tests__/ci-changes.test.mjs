import assert from "node:assert/strict";
import { test } from "node:test";
import { classify } from "../ci/changes.mjs";

// T005 Task 13b part D: the CI path filter.
const none = { app: false, db: false, landing: false };
const all = { app: true, db: true, landing: true };

test("docs-only changes run nothing heavy", () => {
  assert.deepEqual(classify(["docs/ops/security.md", "README.md", ".superpowers/sdd/plan-T005/x.md", ".superpowers/x.json", "src/notes.md"]), none);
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
