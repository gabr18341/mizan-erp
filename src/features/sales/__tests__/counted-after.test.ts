import { beforeEach, describe, expect, it, vi } from "vitest";

type Row = Record<string, unknown>;
const db = vi.hoisted(() => ({ tables: {} as Record<string, unknown[]>, asked: [] as [string, ...unknown[]][] }));
function builder(table: string) {
  const b: Row = {};
  for (const m of ["select", "eq", "gt", "in", "not", "order", "limit"]) b[m] = (...a: unknown[]) => { db.asked.push([`${table}.${m}`, ...a]); return b; };
  b.maybeSingle = () => Promise.resolve({ data: (db.tables[table] ?? [])[0] ?? null, error: null });
  b.then = (ok: (r: unknown) => unknown) => Promise.resolve({ data: db.tables[table] ?? [], error: null }).then(ok);
  return b;
}
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ from: builder }) }));

import { countsThatSaw } from "../counted-after";
import type { CountedLine, SaleMove } from "../counted-after";
import { salesRepo } from "../repository";

const move = (over: Partial<SaleMove> = {}): SaleMove => ({ item_id: "rice", warehouse_id: "w1", move_date: "2026-12-20T10:00:00+00:00", created_at: "2026-12-20T10:00:00.5+00:00", ...over });
const line = (counted_at: string | null, over: Partial<CountedLine> = {}, count: Partial<CountedLine["stock_counts"]> = {}): CountedLine =>
  ({ item_id: "rice", counted_at, ...over, stock_counts: { id: "k1", number: "CNT-1", warehouse_id: "w1", started_at: "2026-12-20T09:00:00+00:00", ...count } });
const saw = (moves: SaleMove[], lines: CountedLine[]) => countsThatSaw(moves, lines, "Africa/Khartoum").map((k) => k.number);

describe("whether a posted count found the goods of the sale", () => {
  it("counted after the sale: yes; before it, in a count posted after it: no", () => {
    expect(saw([move()], [line("2026-12-20T10:00:01+00:00")])).toEqual(["CNT-1"]);
    expect(saw([move()], [line("2026-12-20T09:59:59.9+00:00")])).toEqual([]);
  });
  it("the moment is the move's own, to the microsecond: at it is after it, as the count reads it", () => {
    expect(saw([move()], [line("2026-12-20T10:00:00.5+00:00")])).toEqual(["CNT-1"]);
    expect(saw([move()], [line("2026-12-20T10:00:00.499999+00:00")])).toEqual([]);
  });
  it("a sale dated before the day it was entered has the clock of its date, by the company's day", () => {
    const late = move({ move_date: "2026-12-19T21:59:59.999999+00:00", created_at: "2026-12-20T10:00:00+00:00" });
    expect(saw([late], [line("2026-12-20T08:00:00+00:00")])).toEqual(["CNT-1"]);
    expect(saw([late], [line("2026-12-19T12:00:00+00:00")])).toEqual([]);
    // 23:00 and 00:30 UTC are one day in Khartoum (UTC+2): the time it was entered decides
    expect(saw([move({ move_date: "2026-12-19T23:00:00+00:00", created_at: "2026-12-20T00:30:00+00:00" })], [line("2026-12-20T00:10:00+00:00")])).toEqual([]);
  });
  it("a line without its moment: the start of its count", () => {
    expect(saw([move()], [line(null, {}, { started_at: "2026-12-20T11:00:00+00:00" })])).toEqual(["CNT-1"]);
    expect(saw([move()], [line(null)])).toEqual([]);
  });
  it("the same item in the same warehouse only", () => {
    expect(saw([move()], [line("2026-12-21T10:00:00+00:00", { item_id: "sugar" }), line("2026-12-21T10:00:00+00:00", {}, { warehouse_id: "w2" })])).toEqual([]);
  });
  it("each count once, the first given first", () => {
    const at = "2026-12-21T10:00:00+00:00";
    expect(saw([move(), move({ item_id: "sugar" })], [line(at, {}, { id: "k2", number: "CNT-2" }), line(at), line(at, { item_id: "sugar" })])).toEqual(["CNT-2", "CNT-1"]);
  });
});

describe("the read", () => {
  const inv = { id: "i1", postedAt: "2026-12-20T10:00:00+00:00" };
  beforeEach(() => { db.asked = []; db.tables = { companies: [{ timezone: "Africa/Khartoum" }], stock_moves: [move()], stock_count_lines: [line("2026-12-21T10:00:00+00:00")] }; });
  it("an ordinary sale: its own sale moves, and the lines of counts posted after it", async () => {
    expect(await salesRepo.countsAfterSale("c", inv)).toEqual([{ id: "k1", number: "CNT-1" }]);
    expect(db.asked).toEqual(expect.arrayContaining([["stock_moves.eq", "source_type", "sales_invoice"], ["stock_moves.eq", "source_id", "i1"], ["stock_moves.eq", "move_type", "sale"],
      ["stock_count_lines.eq", "stock_counts.status", "posted"], ["stock_count_lines.gt", "stock_counts.posted_at", inv.postedAt]]));
  });
  it("delivered later: the invoice itself moved no goods, so no count is asked about", async () => {
    db.tables.stock_moves = [];
    expect(await salesRepo.countsAfterSale("c", inv)).toEqual([]);
    expect(db.asked.some(([m]) => m.startsWith("stock_count_lines"))).toBe(false);
  });
});
