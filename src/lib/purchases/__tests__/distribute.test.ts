import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import type { ShareLine } from "@/types/distributions";
import { carried, shareOut, requestsOf } from "../distribute";

const line = (id: string, u: string, ordered: string, net: string, weight: string | null = null): ShareLine => ({ id, itemName: id, unitName: "", factor: "1", qty: ordered, ordered, u, net, weight, before: "0" });
const text = (m: ReturnType<typeof shareOut>) => (typeof m === "string" ? m : [...m.values()].map((v) => unitsToFixed(v, 2)).join(","));
const c = (v: string) => parseUnits(v, 2)!;

describe("the shares of the window are the server's", () => {
  // 1,000 random shipments put through expense_distribution_post on a real database: amount|basis|kept,ordered,net,kilograms of the line;...|its shares ("-": a line nothing is kept of)
  const cases = fs.readFileSync(path.join(__dirname, "distribute-server.txt"), "utf8").trim().split("\n");
  it("for 1,000 random shipments, to the piastre", () => {
    expect(cases.length).toBe(1000);
    const wrong = cases.filter((row) => {
      const [amount, basis, ls, want] = row.split("|");
      const lines = ls.split(";").map((l, i) => { const [u, o, n, w] = l.split(","); return line(String(i), u, o, n, w === "-" ? null : w); });
      const got = shareOut(c(amount), lines, basis as "value");
      if (want === "loss") return !(got === "basis");
      if (want === "weight_required") return got !== "weight";
      return typeof got === "string" || lines.map((l) => (got.has(l.id) ? unitsToFixed(got.get(l.id)!, 2) : "-")).join(",") !== want;
    });
    expect(wrong).toEqual([]);
  });
  it("note #000404 of the accountant", () => {
    const ls = [line("a", "100", "100", "5000.00"), line("b", "50", "50", "10000.00")];
    expect([text(shareOut(c("2852.25"), ls, "quantity")), text(shareOut(c("639.40"), ls, "value")), text(shareOut(c("12968.34"), ls, "quantity"))]).toEqual(["1901.50,950.75", "213.13,426.27", "8645.56,4322.78"]);
  });
  it("free goods alone have no value to share by; a line without kilograms is named; nothing kept of a line: no share", () => {
    expect(shareOut(c("5"), [line("a", "4", "4", "0")], "value")).toBe("basis");
    expect(shareOut(c("5"), [line("a", "4", "4", "9", "2"), line("b", "1", "1", "9")], "weight")).toBe("weight");
    expect([...(shareOut(c("5"), [line("a", "0", "4", "9"), line("b", "1", "1", "9")], "weight") as string)].join("")).toBe("weight");
    expect(text(shareOut(c("5"), [line("a", "0", "4", "9"), line("b", "1", "1", "9")], "value"))).toBe("5.00");
  });
});

describe("what a line still carries of a distribution", () => {
  const q = (v: number) => BigInt(v) * BigInt(1_000_000);
  it("all of it while nothing moved; its part on the way after a receipt; less what went back to the supplier", () => {
    const s = { amount: c("120"), live: q(12), returnedThen: q(0) };
    expect(carried(s, { open: q(12), received: q(0), returned: q(0), transit: c("120"), arrived: c("0") })).toBe(c("120"));
    expect(carried(s, { open: q(2), received: q(10), returned: q(0), transit: c("20"), arrived: c("100") })).toBe(c("120"));
    expect(carried(s, { open: q(2), received: q(10), returned: q(2), transit: c("20"), arrived: c("80") })).toBe(c("100"));
  });
});

it("an edit's request is answered by the distribution it made, in any order of the rows; a cancel's by the one it cancelled", () => {
  const rows = [{ number: "EXD-2", requests: ["edit", "cancel"] }, { number: "EXD-1", requests: ["first", "edit"] }];
  for (const r of [rows, [...rows].reverse()]) expect(requestsOf(r)).toEqual({ first: "EXD-1", edit: "EXD-2", cancel: "EXD-2" });
});
