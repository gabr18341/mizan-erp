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

// final fix wave C: the landing project (Root Directory marketing/landing) runs the same root vercel.json ignoreCommand from its own
// directory. The command finds the script from the git top level and answers only 0 or 1 (never 127); the script tells the projects apart
// by `git rev-parse --show-prefix`.
describe("vercel.json ignoreCommand, run from each project's Root Directory", () => {
  const command = (JSON.parse(fs.readFileSync(path.join(__dirname, "..", "..", "vercel.json"), "utf8")) as { ignoreCommand: string }).ignoreCommand;
  let r: string;
  const g = (...a: string[]) => execFileSync("git", a, { cwd: r, encoding: "utf8" }).trim();
  const put = (f: string, c: string) => { fs.mkdirSync(path.dirname(path.join(r, f)), { recursive: true }); fs.writeFileSync(path.join(r, f), c); };
  const save = (msg: string) => { g("add", "-A"); g("commit", "-q", "-m", msg); return g("rev-parse", "HEAD"); };
  const from = (dir: string, env: Record<string, string>) =>
    spawnSync("sh", ["-c", command], { cwd: path.join(r, dir), env: { ...process.env, VERCEL_GIT_PREVIOUS_SHA: "", VERCEL_GIT_COMMIT_SHA: "", ...env }, encoding: "utf8" }).status;
  let start: string;
  beforeAll(() => {
    r = fs.mkdtempSync(path.join(os.tmpdir(), "ignore-cmd-"));
    g("init", "-q"); g("config", "user.email", "t@t"); g("config", "user.name", "t"); g("config", "commit.gpgsign", "false");
    put("scripts/vercel-ignore-build.sh", fs.readFileSync(script, "utf8"));
    put("vercel.json", "{}\n"); put("src/a.ts", "a"); put("docs/a.md", "a"); put("marketing/landing/src/page.tsx", "p"); put("marketing/other/x.md", "x");
    start = save("base");
  });
  afterAll(() => fs.rmSync(r, { recursive: true, force: true }));

  it("landing: an app-only change skips; a change under marketing/landing/ builds", () => {
    put("src/b.ts", "b");
    const appOnly = save("app only");
    expect(from("marketing/landing", { VERCEL_GIT_PREVIOUS_SHA: start, VERCEL_GIT_COMMIT_SHA: appOnly })).toBe(0);
    expect(from("", { VERCEL_GIT_PREVIOUS_SHA: start, VERCEL_GIT_COMMIT_SHA: appOnly })).toBe(1);
    put("marketing/landing/src/page.tsx", "p2");
    const landing = save("landing");
    expect(from("marketing/landing", { VERCEL_GIT_PREVIOUS_SHA: appOnly, VERCEL_GIT_COMMIT_SHA: landing })).toBe(1);
    // the app skips a landing-only change (marketing/ is not the app)
    expect(from("", { VERCEL_GIT_PREVIOUS_SHA: appOnly, VERCEL_GIT_COMMIT_SHA: landing })).toBe(0);
    start = landing;
  });
  it("landing: docs or another marketing folder skip; the deploy configuration builds", () => {
    put("docs/b.md", "b"); put("marketing/other/y.md", "y");
    const docs = save("docs");
    expect(from("marketing/landing", { VERCEL_GIT_PREVIOUS_SHA: start, VERCEL_GIT_COMMIT_SHA: docs })).toBe(0);
    put("vercel.json", "{\"x\":1}\n");
    const conf = save("vercel.json");
    expect(from("marketing/landing", { VERCEL_GIT_PREVIOUS_SHA: docs, VERCEL_GIT_COMMIT_SHA: conf })).toBe(1);
    start = conf;
  });
  it("landing, in doubt, builds: no previous SHA, an unknown SHA, an empty diff", () => {
    expect(from("marketing/landing", { VERCEL_GIT_COMMIT_SHA: start })).toBe(1);
    expect(from("marketing/landing", { VERCEL_GIT_PREVIOUS_SHA: "0".repeat(40), VERCEL_GIT_COMMIT_SHA: start })).toBe(1);
    expect(from("marketing/landing", { VERCEL_GIT_PREVIOUS_SHA: start, VERCEL_GIT_COMMIT_SHA: start })).toBe(1);
  });
  it("a project directory the script does not know builds (a subdirectory of the app is not the app)", () => {
    put("src/c.ts", "c");
    const c = save("app");
    expect(from("marketing/other", { VERCEL_GIT_PREVIOUS_SHA: start, VERCEL_GIT_COMMIT_SHA: c })).toBe(1);
    expect(from("src", { VERCEL_GIT_PREVIOUS_SHA: start, VERCEL_GIT_COMMIT_SHA: c })).toBe(1);
    start = c;
  });
  it("never 127: outside a git work tree, or without the script, the command builds (1)", () => {
    const bare = fs.mkdtempSync(path.join(os.tmpdir(), "ignore-nogit-"));
    try {
      expect(spawnSync("sh", ["-c", command], { cwd: bare, encoding: "utf8" }).status).toBe(1);
    } finally {
      fs.rmSync(bare, { recursive: true, force: true });
    }
    fs.renameSync(path.join(r, "scripts/vercel-ignore-build.sh"), path.join(r, "scripts/moved.sh"));
    try {
      expect(from("marketing/landing", { VERCEL_GIT_PREVIOUS_SHA: start, VERCEL_GIT_COMMIT_SHA: start })).toBe(1);
    } finally {
      fs.renameSync(path.join(r, "scripts/moved.sh"), path.join(r, "scripts/vercel-ignore-build.sh"));
    }
  });
});
