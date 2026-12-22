import { readFileSync } from "node:fs";
import { beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ calls: [] as unknown[][], row: null as Record<string, string | null> | null, error: null as { code: string } | null, me: "me" as string | null }));
vi.mock("../server", () => ({ createServerClient: async () => ({
  auth: { getClaims: async () => ({ data: db.me ? { claims: { sub: db.me } } : null, error: null }) },
  from: (t: string) => {
    db.calls.push(["from", t]);
    const q: Record<string, unknown> = {};
    for (const m of ["select", "eq", "in", "gte", "order"]) q[m] = (...a: unknown[]) => { db.calls.push([m, ...a]); return q; };
    q.limit = async () => ({ data: db.row ? [db.row] : [], error: db.error });
    return q;
  },
}) }));
import { madeSince, recordedUnder } from "../recorded";

beforeEach(() => { Object.assign(db, { calls: [], row: null, error: null, me: "me" }); vi.useFakeTimers({ now: Date.parse("2026-12-22T10:00:10Z") }); });

describe("what an earlier press left, read with the member's session", () => {
  it("recordedUnder: the document of this company under this request id; a failed read throws", async () => {
    db.row = { id: "v", number: "RC-7", status: "posted" };
    expect(await recordedUnder("vouchers", "c", "r")).toEqual({ id: "v", label: "RC-7", status: "posted" });
    expect(db.calls).toEqual([["from", "vouchers"], ["select", "id,status,number"], ["eq", "company_id", "c"], ["eq", "client_request_id", "r"]]);
    db.row = null;
    expect(await recordedUnder("purchase_returns", "c", "r")).toBeNull();
    db.error = { code: "42501" };
    vi.spyOn(console, "error").mockImplementation(() => {});
    await expect(recordedUnder("vouchers", "c", "r")).rejects.toThrow();
  });
  it("madeSince: only his own, of this company, under a name he sent, since the first of the lost presses", async () => {
    db.row = { id: "k", name: "علي" };
    expect(await madeSince("customers", "c", { names: ["علي", "علي أحمد"], agoMs: 5000 })).toEqual({ id: "k", label: "علي", status: "made" });
    expect(db.calls).toContainEqual(["eq", "company_id", "c"]);
    expect(db.calls).toContainEqual(["eq", "created_by", "me"]);
    expect(db.calls).toContainEqual(["in", "name", ["علي", "علي أحمد"]]);
    expect(db.calls).toContainEqual(["gte", "created_at", "2026-12-22T10:00:00.000Z"]);
    db.me = null;
    await expect(madeSince("customers", "c", { names: ["x"], agoMs: 0 })).rejects.toThrow();
  });
  it("a salary is kept by its date, so a change of one is found too, and only this employee's", async () => {
    await madeSince("employee_salary", "c", { names: ["2026-12-01"], agoMs: 0 }, { column: "employee_id", id: "e" });
    expect(db.calls).toContainEqual(["eq", "updated_by", "me"]);
    expect(db.calls).toContainEqual(["eq", "employee_id", "e"]);
  });
  it("every table and column asked for exists in the database types", async () => {
    const source = readFileSync("src/lib/supabase/recorded.ts", "utf8");
    const types = readFileSync("src/types/database.ts", "utf8");
    const asked = [...source.matchAll(/(\w+): \["(\w+)", (?:"(\w+)"|null)\]/g)];
    expect(asked.length).toBeGreaterThan(30);
    for (const [, table, a, b] of asked) {
      const row = new RegExp(`"${table}": \\{\\s*Row: \\{([^}]*)\\}`).exec(types)?.[1] ?? "";
      const byRequest = /request_id$/.test(a);
      for (const c of ["id", "company_id", a, b, ...(byRequest ? ["status"] : ["created_by", "created_at"])]) if (c) expect(row, `${table}.${c}`).toContain(`"${c}":`);
    }
  });
});
