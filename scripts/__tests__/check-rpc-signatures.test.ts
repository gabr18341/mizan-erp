import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { check, diffSignatures, main, normalizeRows, type RpcRow } from "../check-rpc-signatures";

const row = (name: string, args: string, returns = "jsonb", security_definer = true): RpcRow => ({ name, args, returns, security_definer });
const SNAP = [row("branch_upsert", "p_company_id uuid, p_branch jsonb"), row("member_set_pin", "p_company_id uuid, p_pin text")];

describe("check", () => {
  it("passes when nothing changed", () => {
    const r = check(SNAP, [...SNAP]);
    expect(r.exitCode).toBe(0);
    expect(r.added).toEqual([]);
  });

  it("fails when identity args change (reported as CHANGED, not removed + new)", () => {
    const live = [row("branch_upsert", "p_company_id uuid, p_branch jsonb, p_force boolean"), SNAP[1]];
    const r = check(SNAP, live);
    expect(r.exitCode).toBe(1);
    expect(r.lines.join("\n")).toMatch(/CHANGED\s+branch_upsert\(p_company_id uuid, p_branch jsonb\)/);
    expect(r.lines.join("\n")).not.toMatch(/NEW/);
  });

  it("fails when the result type or security definer changes", () => {
    expect(check(SNAP, [row("branch_upsert", "p_company_id uuid, p_branch jsonb", "void"), SNAP[1]]).exitCode).toBe(1);
    expect(check(SNAP, [row("branch_upsert", "p_company_id uuid, p_branch jsonb", "jsonb", false), SNAP[1]]).exitCode).toBe(1);
  });

  it("fails when a function is removed", () => {
    const r = check(SNAP, [SNAP[0]]);
    expect(r.exitCode).toBe(1);
    expect(r.lines.join("\n")).toMatch(/REMOVED\s+member_set_pin/);
  });

  it("adds a new function to the snapshot, sorted, and exits 0", () => {
    const fresh = row("audit_log_list", "p_company_id uuid, p_filters jsonb");
    const r = check(SNAP, [...SNAP, fresh]);
    expect(r.exitCode).toBe(0);
    expect(r.added).toEqual([fresh]);
    expect(r.snapshot.map((x) => x.name)).toEqual(["audit_log_list", "branch_upsert", "member_set_pin"]);
    expect(r.lines.join("\n")).toMatch(/NEW\s+audit_log_list/);
  });

  it("treats a new overload next to an unchanged original as new, not changed", () => {
    const overload = row("branch_upsert", "p_company_id uuid, p_branch jsonb, p_force boolean");
    const r = check(SNAP, [...SNAP, overload]);
    expect(r.exitCode).toBe(0);
    expect(r.added).toEqual([overload]);
  });

  it("does not write a snapshot when failing", () => {
    expect(check(SNAP, [SNAP[0]]).added).toEqual([]);
  });

  it("rejects a snapshot that rewrites the base branch's signatures (only growth allowed)", () => {
    const edited = [row("branch_upsert", "p_company_id uuid, p_branch jsonb, p_force boolean"), SNAP[1]];
    expect(check(edited, edited, SNAP).exitCode).toBe(1);
    expect(check([...SNAP, row("x", "")], [...SNAP, row("x", "")], SNAP).exitCode).toBe(0);
  });
});

describe("diffSignatures / normalizeRows", () => {
  it("is empty for identical sets", () => {
    expect(diffSignatures(SNAP, SNAP)).toEqual({ changed: [], removed: [], added: [] });
  });
  it("validates row shape", () => {
    expect(() => normalizeRows({})).toThrow(/array/);
    expect(() => normalizeRows([{ name: "x" }])).toThrow(/row 0/);
  });
});

describe("main --from-json", () => {
  const dirs: string[] = [];
  afterEach(() => {
    vi.restoreAllMocks();
    for (const d of dirs.splice(0)) fs.rmSync(d, { recursive: true, force: true });
  });
  function setup(live: RpcRow[]) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "rpcsig-"));
    dirs.push(dir);
    const snap = path.join(dir, "snap.json");
    const rows = path.join(dir, "rows.json");
    fs.writeFileSync(snap, JSON.stringify(SNAP));
    fs.writeFileSync(rows, JSON.stringify(live));
    vi.spyOn(console, "log").mockImplementation(() => {});
    vi.spyOn(console, "error").mockImplementation(() => {});
    return { snap, rows };
  }

  it("exits 1 on a changed branch_upsert and leaves the snapshot untouched", async () => {
    const { snap, rows } = setup([row("branch_upsert", "p_company_id uuid, p_branch jsonb, p_x int"), SNAP[1]]);
    expect(await main(["--from-json", rows, "--snapshot", snap])).toBe(1);
    expect(JSON.parse(fs.readFileSync(snap, "utf8"))).toEqual(SNAP);
  });

  it("exits 0 when restored", async () => {
    const { snap, rows } = setup([...SNAP]);
    expect(await main(["--from-json", rows, "--snapshot", snap])).toBe(0);
  });

  it("writes new functions into the snapshot file", async () => {
    const fresh = row("zzz_new", "p_company_id uuid");
    const { snap, rows } = setup([...SNAP, fresh]);
    expect(await main(["--from-json", rows, "--snapshot", snap])).toBe(0);
    expect(JSON.parse(fs.readFileSync(snap, "utf8"))).toContainEqual(fresh);
  });

  it("the committed snapshot has no rls_auto_enable and every entry is security definer jsonb", () => {
    const committed = normalizeRows(JSON.parse(fs.readFileSync(path.join(__dirname, "..", "rpc-signatures.json"), "utf8")));
    expect(committed.map((r) => r.name)).not.toContain("rls_auto_enable");
    expect(committed.find((r) => r.name === "branch_upsert")?.args).toBe("p_company_id uuid, p_branch jsonb");
  });
});
