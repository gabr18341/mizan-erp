import { createClient } from "@supabase/supabase-js";
import { readFileSync } from "node:fs";
import { beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ calls: [] as unknown[][], row: null as Record<string, string | null> | null, rows: null as Record<string, string | null>[] | null, error: null as { code: string } | null, me: "me" as string | null, real: null as unknown }));
vi.mock("../server", () => ({ createServerClient: async () => ({
  auth: { getClaims: async () => ({ data: db.me ? { claims: { sub: db.me } } : null, error: null }) },
  from: (t: string) => {
    if (db.real) return db.real;
    db.calls.push(["from", t]);
    const q: Record<string, unknown> = {};
    for (const m of ["select", "eq", "filter", "gte", "order"]) q[m] = (...a: unknown[]) => { db.calls.push([m, ...a]); return q; };
    q.limit = async () => ({ data: db.rows ?? (db.row ? [db.row] : []), error: db.error });
    return q;
  },
}) }));
import { changedByOther, madeSince, recordedUnder } from "../recorded";

beforeEach(() => { Object.assign(db, { calls: [], row: null, rows: null, error: null, me: "me", real: null }); vi.useFakeTimers({ now: Date.parse("2026-12-22T10:00:10Z") }); });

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
    db.row = { id: "k", name: "علي", phone: "0911" };
    expect(await madeSince("customers", "c", { names: ["علي", "علي أحمد"], agoMs: 5000 })).toEqual({ id: "k", label: "علي", status: "made", about: "0911" });
    expect(db.calls).toContainEqual(["eq", "company_id", "c"]);
    expect(db.calls).toContainEqual(["eq", "created_by", "me"]);
    expect(db.calls).toContainEqual(["filter", "name", "in", '("علي","علي أحمد")']);
    expect(db.calls).toContainEqual(["gte", "created_at", "2026-12-22T09:50:05.000Z"]);
    db.me = null;
    await expect(madeSince("customers", "c", { names: ["x"], agoMs: 0 })).rejects.toThrow();
  });
  it("a salary is kept by its date, so a change of one is found too, and only this employee's", async () => {
    await madeSince("employee_salary", "c", { names: ["2026-12-01"], agoMs: 0 }, { employee_id: "e" });
    expect(db.calls).toContainEqual(["eq", "updated_by", "me"]);
    expect(db.calls).toContainEqual(["eq", "employee_id", "e"]);
  });
  // A1: the first press arrived in 1 s, the second took 20 s: agoMs is the browser's, created_at the arrival's
  it("a second press much slower on the line than the first still finds what the first made, and a day later too", async () => {
    const from = async (agoMs: number) => { db.calls = []; await madeSince("customers", "c", { names: ["علي"], agoMs }); return Date.parse(db.calls.find((x) => x[0] === "gte")![2] as string); };
    vi.setSystemTime(Date.parse("2026-12-22T10:01:00Z"));
    expect(await from(40_000)).toBeLessThanOrEqual(Date.parse("2026-12-22T10:00:01Z"));
    expect(await from(30 * 3_600_000)).toBeLessThan(Date.parse("2026-12-21T04:01:00Z"));
  });
  it("a record the form knew before the lost press is not taken for the one it made (a second equal addition to a payslip)", async () => {
    db.rows = [{ id: "second", reason: "عيد" }, { id: "first", reason: "عيد" }];
    const find = (known: string[]) => madeSince("payroll_adjustments", "c", { names: ["عيد"], agoMs: 1, known }, { line_id: "l" });
    expect(await find(["first"])).toMatchObject({ id: "second" });
    expect(await find(["first", "second"])).toBeNull();
    db.rows = [{ id: "b", item_unit_id: "u", barcode: "629100" }];
    expect(await madeSince("item_barcodes", "c", { names: ["u"], agoMs: 1, known: ["629100"] })).toBeNull();
    // a payroll run cancelled since is nothing to go back to
    db.rows = [{ id: "r", number: "PR-1", status: "cancelled" }];
    expect(await madeSince("payroll_runs", "c", { names: ["2026-12-01"], agoMs: 1 })).toBeNull();
  });
  it("changedByOther: only a last change that is someone else's", async () => {
    db.row = { id: "d", number: null, status: "draft", updated_by: "him" };
    expect(await changedByOther("purchase_invoices", "c", "d")).toEqual({ id: "d", label: null, status: "draft" });
    db.row = { ...db.row, updated_by: "me" };
    expect(await changedByOther("purchase_invoices", "c", "d")).toBeNull();
    db.row = null;
    expect(await changedByOther("purchase_invoices", "c", "d")).toBeNull();
  });
  // A2/C3: through the real client, by the address it asks for
  it("names with quotes, backslashes, commas and brackets reach the database as they were typed", async () => {
    let url = "";
    const fetch = async (u: unknown) => { url = String(u); return new Response("[]", { headers: { "content-type": "application/json" } }); };
    const real = createClient("http://x.test", "k", { auth: { persistSession: false, autoRefreshToken: false }, global: { fetch } });
    db.real = real.from("customers");
    await madeSince("customers", "c", { names: ['النور (فرع "بحري")', "a\\b, c", "علي"], agoMs: 1 });
    expect(new URL(url).searchParams.get("name")).toBe('in.("النور (فرع \\"بحري\\")","a\\\\b, c","علي")');
    expect(new URL(url).searchParams.get("created_by")).toBe("eq.me");
  });
  it("every table and column asked for exists in the database types", async () => {
    const source = readFileSync("src/lib/supabase/recorded.ts", "utf8");
    const types = readFileSync("src/types/database.ts", "utf8");
    const asked = [...source.matchAll(/(\w+): \["(\w+)", (?:"(\w+)"|null)(?:, (?:"(\w+)"|null), (?:"(\w+)"|null))?\]/g)];
    expect(asked.length).toBeGreaterThan(30);
    for (const [, table, a, b, about, of] of asked) {
      const row = new RegExp(`"${table}": \\{\\s*Row: \\{([^}]*)\\}`).exec(types)?.[1] ?? "";
      const byRequest = /request_id$/.test(a);
      for (const c of ["id", "company_id", a, b, about, of, ...(byRequest ? ["status"] : ["created_by", "created_at"])]) if (c) expect(row, `${table}.${c}`).toContain(`"${c}":`);
    }
  });
});
