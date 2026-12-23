import { describe, expect, it } from "vitest";
import {
  INVENTORY_REPORTS, REPORT_DEFS, checkChoices, csvFileName, decodeAfter, encodeAfter, filterDate, isInventoryReport, queryFromSearch, reportsFor, rpcFilters,
  searchOf, toCsv, toTable, toView,
} from "../reports";
import type { CsvWords } from "../reports";

const W = "11111111-1111-4111-8111-111111111111";
const B = "22222222-2222-4222-8222-222222222222";
const words: CsvWords = { moveType: (t) => `mt:${t}`, status: (s) => `st:${s}`, reason: (r) => `rs:${r}`, level: (l) => `lv:${l}`, kind: (k) => `k:${k}`, neverSold: "never",
  count: (k, n) => `${k}#${n}` };
const COST_KEY = /cost|value|avg|rounding/i;

describe("the ten report definitions (migration 11)", () => {
  it("names every report RPC once; valuation is the only cost-only report", () => {
    expect(INVENTORY_REPORTS).toHaveLength(10);
    expect(new Set(Object.values(REPORT_DEFS).map((d) => d.rpc)).size).toBe(10);
    expect(INVENTORY_REPORTS.filter((k) => REPORT_DEFS[k].cost === "only")).toEqual(["valuation"]);
    expect(INVENTORY_REPORTS.filter((k) => REPORT_DEFS[k].cost === "mixed")).toEqual(["item-card", "count-differences", "write-offs"]);
    expect(isInventoryReport("balances")).toBe(true);
    expect(isInventoryReport("trial-balance")).toBe(false);
  });
  it("a member without inventory.cost.view is not offered the valuation", () => {
    expect(reportsFor(false)).not.toContain("valuation");
    expect(reportsFor(false)).toHaveLength(9);
    expect(reportsFor(true)).toHaveLength(10);
  });
});

describe("URL filters -> RPC filters", () => {
  it("dates: ISO or day/month/year as typed (a GET form before JavaScript), Arabic digits too; a non-date is an error", () => {
    expect(filterDate("2026-12-03")).toBe("2026-12-03");
    expect(filterDate("3/12/2026")).toBe("2026-12-03");
    expect(filterDate("٠٣/١٢/٢٠٢٦")).toBe("2026-12-03");
    expect(filterDate("31/02/2026")).toBeNull();
    expect(filterDate("x")).toBeNull();
    expect(filterDate(undefined)).toBeUndefined();
  });
  it("an item code is kept as given (codes are stored as typed); its Latin-digit form comes beside it only when it differs (T007 Task 6)", () => {
    expect(queryFromSearch("item-card", { item: " ٠٠١٢٣ " }).query).toEqual({ itemCode: "٠٠١٢٣", itemCodeLatin: "00123" });
    expect(queryFromSearch("item-card", { item: "۱۲A" }).query).toEqual({ itemCode: "۱۲A", itemCodeLatin: "12A" });
    expect(queryFromSearch("item-card", { item: "SUG1" }).query).toEqual({ itemCode: "SUG1" });
    expect(queryFromSearch("item-card", new URLSearchParams(`item=${encodeURIComponent("ص-٧")}`)).query).toEqual({ itemCode: "ص-٧", itemCodeLatin: "ص-7" });
  });
  it("only the keys the report has; the branch is the shell's (one id), never 'all' when none is chosen", () => {
    const { query, errors } = queryFromSearch("balances", { warehouse: W, category: W, item: "SUG1", zero: "1", from: "2026-01-01", days: "9", reason: "lost" });
    expect(errors).toEqual({});
    expect(query).toEqual({ warehouseId: W, categoryId: W, itemCode: "SUG1", zero: true });
    expect(rpcFilters("balances", query, { branchId: B, itemId: W, limit: 500 })).toEqual({
      limit: 500, branch_ids: [B], warehouse_ids: [W], category_id: W, item_id: W, include_zero: true });
    expect(rpcFilters("balances", {}, { branchId: null, limit: 500 })).toEqual({ limit: 500 });
  });
  it("in transit takes the warehouse only; write-offs take the window and the reason", () => {
    expect(rpcFilters("in-transit", queryFromSearch("in-transit", { warehouse: W, category: W, item: "X" }).query, { branchId: null, itemId: W, limit: 1000 }))
      .toEqual({ limit: 1000, warehouse_ids: [W] });
    const q = queryFromSearch("write-offs", { from: "01/11/2026", to: "2026-11-30", reason: "damaged" }).query;
    expect(rpcFilters("write-offs", q, { branchId: B, limit: 1000 })).toEqual({ limit: 1000, branch_ids: [B], from: "2026-11-01", to: "2026-11-30", reason: "damaged" });
  });
  it("bad values become field errors and are not sent", () => {
    expect(queryFromSearch("expiry", { days: "-1", warehouse: "nope" }).errors).toEqual({ days: "invalid", warehouse: "invalid" });
    expect(queryFromSearch("slow-moving", { days: "0" }).errors).toEqual({ days: "invalid" });
    expect(queryFromSearch("expiry", { days: "0" }).query.days).toBe(0);
    expect(queryFromSearch("write-offs", { reason: "theft" }).errors).toEqual({ reason: "invalid" });
    expect(queryFromSearch("count-differences", { to: "2026-13-01" }).errors).toEqual({ to: "invalid" });
  });
  it("the keyset of a page travels as one URL parameter and back", () => {
    const next = { code: "سكر-1", warehouse_code: "MAIN", batch_no: "" };
    const v = encodeAfter(next);
    expect(v).toMatch(/^[A-Za-z0-9_-]+$/);
    expect(decodeAfter(v)).toEqual(next);
    expect(queryFromSearch("balances", { after: v }).query.after).toEqual(next);
    expect(queryFromSearch("balances", { after: "!!" }).errors).toEqual({ after: "invalid" });
    expect(queryFromSearch("low-stock", { after: v }).query.after).toBeUndefined();
  });
  it("searchOf keeps the filters, replaces and drops keys", () => {
    expect(searchOf({ branch: B, warehouse: W, after: "x" }, { format: "csv" }, ["after"])).toBe(`branch=${B}&warehouse=${W}&format=csv`);
  });
});

describe("answers -> views: cost only when allowed AND returned", () => {
  it("valuation without cost.view holds no value at all (the page never asks; a stray answer is dropped)", () => {
    const v = toView("valuation", { exact: true, rows: [{ item_id: "i", code: "A", name_ar: "أ", qty: 2, avg_cost_base: 1.5, value: 3 }], totals: { value: 3, items: 1, in_transit_value: 9 } }, false);
    expect(JSON.stringify(v)).not.toMatch(/"(avgCost|value)":"\d/);
    expect(v.kind === "valuation" && v.rows).toEqual([]);
  });
  it("valuation with cost.view: the server's totals, never re-summed", () => {
    const v = toView("valuation", { exact: false, rows: [{ item_id: "i", code: "A", name_ar: "أ", qty: "2.000000", avg_cost_base: 1.5, value: 3 }], totals: { value: 999.5, items: 7 } }, true);
    expect(v).toMatchObject({ exact: false, totals: { value: "999.5", items: 7, inTransit: null }, rows: [{ qty: "2", avgCost: "1.5", value: "3" }] });
  });
  it("item card: the four cost keys only with cost_visible and cost.view", () => {
    const raw = { item: { code: "A", name_ar: "أ", base_unit: "حبة" }, from: "2026-01-01", to: "2026-12-03", opening: { qty: 5 }, cost_visible: true,
      rows: [{ move_id: "m", move_date: "2026-02-01T10:00:00Z", move_type: "sale", warehouse_code: "MAIN", batch_no: null, qty: -2, balance: 3, source_type: "x",
        unit_cost_base: 1.5, cost_amount: -3, cost_diff_amount: 0, rounding_amount: 0 }], totals: { in: 0, out: 2, closing: 3 } };
    const a = toView("item-card", raw, true);
    expect(a.kind === "item-card" && a.rows[0].cost).toEqual({ unitCost: "1.5", amount: "-3", diff: "0", rounding: "0" });
    const b = toView("item-card", { ...raw, cost_visible: false }, true);
    expect(JSON.stringify(b)).not.toContain("unitCost");
    const c = toView("item-card", raw, false);
    expect(JSON.stringify(c)).not.toContain("unitCost");
    expect(toTable(c, words, (x) => x).columns.some((k) => k.cost)).toBe(false);
  });
  it("count differences and write-offs: value columns and totals only when the RPC gave them", () => {
    const noCost = toView("count-differences", { from: "a", to: "b", rows: [{ count_id: "c", number: "CNT-1", posted_at: "t", warehouse_code: "W", item_id: "i", code: "A", name_ar: "أ",
      batch_no: null, book_qty: 5, moves_after_qty: 0, counted_qty: 4, diff_qty: -1, status: "loss" }], totals: { lines: 1, gains: 0, losses: 1 } }, true);
    expect(noCost.kind === "count-differences" && noCost.costVisible).toBe(false);
    const t = toTable(noCost, words, (x) => x);
    expect(t.columns.map((c) => c.key).join(",")).not.toMatch(COST_KEY);
    const wo = toView("write-offs", { from: "a", to: "b", rows: [{ move_id: "m", date: "2026-11-05", number: "ADJ-1", kind: "write_off", reason: "damaged", code: "A", name_ar: "أ",
      warehouse_code: "W", batch_no: null, qty: 2, pair_number: null, value: 30 }], totals: { written_off: 1, reversed: 0, value: 30, by_reason: [{ reason: "damaged", written_off: 1, reversed: 0, value: 30 }] } }, true);
    expect(wo.kind === "write-offs" && wo.totals.value).toBe("30");
    expect(toTable(wo, words, (x) => x).rows[0].at(-1)).toBe("30");
    const woNo = toView("write-offs", { from: "a", to: "b", rows: [{ move_id: "m", date: "2026-11-05", number: "ADJ-1", kind: "write_off", reason: "damaged", code: "A", name_ar: "أ",
      warehouse_code: "W", batch_no: null, qty: 2, pair_number: null, value: 30 }], totals: { written_off: 1, reversed: 0, value: 30, by_reason: [] } }, false);
    expect(JSON.stringify(woNo)).not.toContain('"value"');
  });
  it("in transit: the by-item summary is the server's (all transfers), separate from the capped list", () => {
    const v = toView("in-transit", { transfers: [{ id: "t", number: "TRF-1", source_warehouse_code: "A", dest_warehouse_code: "B", sent_at: "s", days_in_transit: 3,
      lines: [{ code: "X", name_ar: "س", batch_no: null, base_qty: 2 }] }], items: [{ code: "X", name_ar: "س", qty: 50 }], truncated: true }, false);
    expect(v).toMatchObject({ truncated: true, items: [{ qty: "50" }], rows: [{ lines: [{ qty: "2" }] }] });
  });
  it("slow moving: never sold reads as such in the export", () => {
    const v = toView("slow-moving", { days: 90, rows: [{ item_id: "i", code: "A", name_ar: "أ", qty: 3, last_sale_date: null, days_since: null }] }, false);
    expect(toTable(v, words, (x) => x).rows[0]).toEqual(["A", "أ", "3", "never", null]);
  });
});

describe("CSV", () => {
  it("BOM, CRLF, formula-like text neutralised, plain numbers (negative too) kept", () => {
    const csv = toCsv(["الصنف", "الكمية"], [["=HYPERLINK(\"x\")", "-2.5"], ["+1 فرع", "3"], [null, "@x"]]);
    expect(csv.startsWith("﻿")).toBe(true);
    expect(csv).toContain("\"'=HYPERLINK(\"\"x\"\")\",-2.5\r\n");
    expect(csv).toContain("'+1 فرع,3\r\n");
    expect(csv).toContain(",'@x\r\n");
  });
  it("an ASCII file name", () => {
    expect(csvFileName("write-offs", "2026-12-03")).toBe("inventory-write-offs-2026-12-03.csv");
    expect(/^[\x20-\x7e]+$/.test(csvFileName("item-card", "2026-12-03"))).toBe(true);
  });
});

describe("refused filter values come back as typed, and a choice must be in the loaded list (I2, minor)", () => {
  it("queryFromSearch keeps the raw text of every refused value, for the field to show it with its error", () => {
    const r = queryFromSearch("slow-moving", { warehouse: "nope", days: "abc" });
    expect(r.errors).toEqual({ warehouse: "invalid", days: "invalid" });
    expect(r.raw).toEqual({ warehouse: "nope", days: "abc" });
    const w = queryFromSearch("write-offs", { from: "99/99/2026", reason: "stolen?" });
    expect(w.raw).toEqual({ from: "99/99/2026", reason: "stolen?" });
    expect(queryFromSearch("balances", { warehouse: W }).raw).toEqual({});
  });
  it("T009: the brand goes to the eight reports that list items, as typed; one too long is refused and not sent", () => {
    const brand = (k: Parameters<typeof queryFromSearch>[0], v: string) => queryFromSearch(k, { brand: v });
    expect(INVENTORY_REPORTS.filter((k) => rpcFilters(k, brand(k, " Kenar ").query, { branchId: null, limit: 1 }).brand === "Kenar")).toHaveLength(8);
    for (const k of ["item-card", "in-transit"] as const) expect(brand(k, "Kenar").query.brand).toBeUndefined();
    expect(brand("balances", "x".repeat(101))).toMatchObject({ query: {}, errors: { brand: "invalid" } });
    expect(rpcFilters("balances", brand("balances", "  ").query, { branchId: null, limit: 1 })).toEqual({ limit: 1 });
  });
  it("checkChoices: a warehouse outside the current branch's list, or a category outside the company's, is not_in_list", () => {
    const whs = [{ id: W, branchId: B }];
    const q = { warehouseId: W, categoryId: B };
    expect(checkChoices(q, { warehouses: whs, categories: [{ id: B }], branchId: B })).toEqual({});
    expect(checkChoices(q, { warehouses: whs, categories: [{ id: B }], branchId: null })).toEqual({});
    expect(checkChoices(q, { warehouses: whs, categories: [{ id: B }], branchId: "33333333-3333-4333-8333-333333333333" })).toEqual({ warehouse: "not_in_list" });
    expect(checkChoices(q, { warehouses: [], categories: [], branchId: null })).toEqual({ warehouse: "not_in_list", category: "not_in_list" });
    // a list that was not loaded (the report has no such filter) checks nothing
    expect(checkChoices(q, { warehouses: null, categories: null, branchId: null })).toEqual({});
    expect(checkChoices({}, { warehouses: [], categories: [], branchId: null })).toEqual({});
  });
});

describe("the export has the page's columns, and its totals rows say what they count (minors 5, 6)", () => {
  const card = toView("item-card", { item: { id: "i", code: "A", name_ar: "أ", base_unit: "حبة" }, from: "2026-01-01", to: "2026-12-04", opening: { qty: 0 }, cost_visible: true,
    totals: { in: 2, out: 0, closing: 2 }, rows: [{ move_id: "m", move_date: "2026-01-02T08:00:00Z", move_type: "opening", warehouse_code: "W", batch_no: null, qty: 2, balance: 2,
      unit_cost_base: 1.5, cost_amount: 3, cost_diff_amount: 0, rounding_amount: 0 }] }, true);
  it("item card: the cost columns are the page's two (amount, cost difference)", () => {
    const tb = toTable(card, words, (x) => x);
    expect(tb.columns.filter((c) => c.cost).map((c) => c.key)).toEqual(["costAmount", "costDiff"]);
    expect(tb.rows[0]).toHaveLength(tb.columns.length);
    for (const r of tb.totals) expect(r).toHaveLength(tb.columns.length);
  });
  const cd = toView("count-differences", { from: "a", to: "b", totals: { gains: 1, losses: 2, lines: 3, gain_value: 10, loss_value: 20, net_value: -10 },
    rows: [{ count_id: "c", number: "CNT-1", posted_at: "t", warehouse_code: "W", item_id: "i", code: "A", name_ar: "أ", batch_no: null,
      book_qty: 1, moves_after: 0, counted_qty: 2, diff_qty: 1, status: "gain", value: 10, cost_diff_amount: 0, rounding_amount: 0 }] }, true);
  it("count differences: the page's value column only; the totals name their counts and keep the difference column empty", () => {
    const tb = toTable(cd, words, (x) => x);
    expect(tb.columns.filter((c) => c.cost).map((c) => c.key)).toEqual(["value"]);
    const diff = tb.columns.findIndex((c) => c.key === "diff");
    expect(tb.totals.map((r) => r[diff])).toEqual([null, null, null]);
    expect(tb.totals.map((r) => r[0])).toEqual(["k:gains — gains#1", "k:losses — losses#2", "k:net"]);
    expect(tb.totals.map((r) => r[tb.columns.length - 1])).toEqual(["10", "20", "-10"]);
  });
  it("write-offs: a reason's totals are words in the kind column, not «1 / 1» in the quantity column", () => {
    const wo = toView("write-offs", { from: "a", to: "b", rows: [], totals: { written_off: 2, reversed: 1, by_reason: [{ reason: "damaged", written_off: 2, reversed: 1 }] } }, false);
    const tb = toTable(wo, words, (x) => x);
    const qty = tb.columns.findIndex((c) => c.key === "qty");
    const kind = tb.columns.findIndex((c) => c.key === "kind");
    expect(tb.totals[0][qty]).toBeNull();
    expect(tb.totals[0][kind]).toBe("writtenOff#2 / reversed#1");
    expect(tb.totals[0][0]).toBe("k:byReason");
  });
});
