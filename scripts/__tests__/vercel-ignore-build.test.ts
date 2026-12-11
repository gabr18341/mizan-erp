import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

const script = path.join(__dirname, "..", "vercel-ignore-build.sh");
let repo: string;
const git = (...a: string[]) => execFileSync("git", a, { cwd: repo, encoding: "utf8" }).trim();
const write = (f: string, c: string) => {
  fs.mkdirSync(path.dirname(path.join(repo, f)), { recursive: true });
  fs.writeFileSync(path.join(repo, f), c);
};
const commit = (msg: string) => { git("add", "-A"); git("commit", "-q", "-m", msg); return git("rev-parse", "HEAD"); };
const run = (env: Record<string, string>) =>
  spawnSync("bash", [script], { cwd: repo, env: { ...process.env, VERCEL_GIT_PREVIOUS_SHA: "", VERCEL_GIT_COMMIT_SHA: "", ...env }, encoding: "utf8" }).status;

let base: string;
beforeAll(() => {
  repo = fs.mkdtempSync(path.join(os.tmpdir(), "ignore-build-"));
  git("init", "-q"); git("config", "user.email", "t@t"); git("config", "user.name", "t"); git("config", "commit.gpgsign", "false");
  write("src/x.ts", "export const x = 'a long enough body so git sees a rename\\n'.repeat(1);\n".repeat(20));
  write("docs/a.md", "a");
  base = commit("base");
});
afterAll(() => fs.rmSync(repo, { recursive: true, force: true }));

describe("vercel-ignore-build.sh (0 = skip, 1 = build)", () => {
  it("builds when there is no previous SHA", () => {
    expect(run({ VERCEL_GIT_COMMIT_SHA: base })).toBe(1);
  });
  it("builds on an empty diff (redeploy of the same commit)", () => {
    expect(run({ VERCEL_GIT_PREVIOUS_SHA: base, VERCEL_GIT_COMMIT_SHA: base })).toBe(1);
  });
  it("skips when only docs/, marketing/ and .superpowers/ changed", () => {
    write("docs/b.md", "b"); write("marketing/m.md", "m"); write(".superpowers/s.md", "s");
    const c = commit("docs only");
    expect(run({ VERCEL_GIT_PREVIOUS_SHA: base, VERCEL_GIT_COMMIT_SHA: c })).toBe(0);
    base = c;
  });
  it("builds when a file moves from src/ to docs/ (rename must not hide the source side)", () => {
    git("mv", "src/x.ts", "docs/x.ts");
    const c = commit("move src to docs");
    expect(run({ VERCEL_GIT_PREVIOUS_SHA: base, VERCEL_GIT_COMMIT_SHA: c })).toBe(1);
  });
  it("builds when an app file changed alongside docs", () => {
    const prev = git("rev-parse", "HEAD");
    write("src/y.ts", "y"); write("docs/c.md", "c");
    const c = commit("mixed");
    expect(run({ VERCEL_GIT_PREVIOUS_SHA: prev, VERCEL_GIT_COMMIT_SHA: c })).toBe(1);
  });
  it("builds when the previous SHA is unknown to git", () => {
    expect(run({ VERCEL_GIT_PREVIOUS_SHA: "0".repeat(40), VERCEL_GIT_COMMIT_SHA: git("rev-parse", "HEAD") })).toBe(1);
  });
});
