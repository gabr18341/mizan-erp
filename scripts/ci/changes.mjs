#!/usr/bin/env node
// CI path filter (T005 Task 13b part D, owner-approved): which job groups a pull request needs, from the files it changes.
// Writes `app=`, `db=`, `landing=` (true|false) to $GITHUB_OUTPUT. Fails OPEN: anything it cannot decide (not a pull request, no base
// sha, git diff failing, the workflow or this script changed) runs everything. The jobs test `!= 'false'`, so a failed `changes` job
// (empty outputs) also runs everything: a filter error can never skip a required check.
//   docs-only (*.md anywhere, .superpowers/**)   -> nothing heavy. A non-markdown file under docs/ is NOT docs: the chart of accounts
//                                                 (docs/accounting/chart-of-accounts.csv) is read by a drift guard of the unit job, so it
//                                                 counts as app + db (fix round 1)
//   marketing/**                                  -> landing
//   supabase/**, scripts/**, src/types/database.ts, package.json, pnpm-lock.yaml -> db (db, db-upgrade, rpc-signatures, types-drift, perf) and app
//   anything else                                 -> app (lint-typecheck, unit, e2e, bundle-size)
//   .github/**, scripts/ci/**                     -> everything
import { execFileSync } from "node:child_process";
import { appendFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

const ALL = { app: true, db: true, landing: true };
const DOCS = [/\.md$/i, /^\.superpowers\//];
/** Data files kept under docs/ that tests and templates read (anything under docs/ that is not markdown). */
const DOCS_DATA = /^docs\//;
const LANDING = [/^marketing\//];
const DB = [/^supabase\//, /^scripts\//, /^src\/types\/database\.ts$/, /^package\.json$/, /^pnpm-lock\.yaml$/];
const EVERYTHING = [/^\.github\//, /^scripts\/ci\//];

/** The job groups a list of changed paths needs. An empty list (nothing to compare) runs everything. */
export function classify(files) {
  if (files.length === 0) return { ...ALL };
  const out = { app: false, db: false, landing: false };
  for (const f of files) {
    if (EVERYTHING.some((re) => re.test(f))) return { ...ALL };
    if (LANDING.some((re) => re.test(f))) { out.landing = true; continue; }
    if (DOCS.some((re) => re.test(f))) continue;
    out.app = true;
    if (DB.some((re) => re.test(f)) || DOCS_DATA.test(f)) out.db = true;
  }
  return out;
}

/** The paths a pull request changes (both sides of a rename). `cwd`: the repository (tests use a scratch one). */
export function changedFiles(base, head, cwd = process.cwd()) {
  // --no-renames: a rename lists both sides (git mv src/x.ts docs/x.md must not read as docs-only), as scripts/vercel-ignore-build.sh
  const text = execFileSync("git", ["diff", "--name-only", "--no-renames", `${base}...${head}`], { encoding: "utf8", cwd });
  return text.split("\n").map((s) => s.trim()).filter(Boolean);
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) {
  const { EVENT, BASE_SHA, HEAD_SHA, GITHUB_OUTPUT } = process.env;
  let result = { ...ALL };
  let why = "not a pull request: everything runs";
  if (EVENT === "pull_request" && BASE_SHA && HEAD_SHA) {
    try {
      const files = changedFiles(BASE_SHA, HEAD_SHA);
      result = classify(files);
      why = `${files.length} changed file(s)`;
    } catch (e) {
      why = `git diff failed (${e instanceof Error ? e.message.split("\n")[0] : e}): everything runs`;
    }
  }
  console.log(`changes: ${why} -> ${JSON.stringify(result)}`);
  const lines = Object.entries(result).map(([k, v]) => `${k}=${v}`).join("\n") + "\n";
  if (GITHUB_OUTPUT) appendFileSync(GITHUB_OUTPUT, lines);
  else process.stdout.write(lines);
}
