import { describe, expect, it } from "vitest";
import { fail, ok } from "@/lib/actions/result";
import { NO_REFUSAL, rowRefusalReducer } from "../row-refusal";
import type { RowRefusal, RowRefusalEvent } from "../row-refusal";

const run = (events: RowRefusalEvent[]): RowRefusal => events.reduce(rowRefusalReducer, NO_REFUSAL);
const stock = fail("IN_USE", { field: "is_active", reason: "has_stock" });

describe("the shared refusal banner of row actions (M2)", () => {
  it("a refusal is shown after its own action", () => {
    expect(run([{ type: "start" }, { type: "done", result: stock }]).refused).toEqual(stock);
  });
  it("a LATER success clears it: the old refusal never stays beside «saved»", () => {
    const s = run([{ type: "start" }, { type: "done", result: stock }, { type: "start" }, { type: "done", result: ok({ id: "w2" }) }]);
    expect(s).toEqual(NO_REFUSAL);
  });
  it("a success whose start was not signalled (a dialog saving) still clears it", () => {
    expect(run([{ type: "done", result: stock }, { type: "done", result: ok({}) }])).toEqual(NO_REFUSAL);
  });
  it("starting another attempt clears it at once, before its answer", () => {
    expect(run([{ type: "done", result: stock }, { type: "start" }])).toEqual(NO_REFUSAL);
  });
  it("a newer refusal replaces the older one", () => {
    const other = fail("INSUFFICIENT_PERMISSION");
    expect(run([{ type: "done", result: stock }, { type: "done", result: other }]).refused).toEqual(other);
  });
  it("a failed request is an offline notice, cleared by the next success", () => {
    expect(run([{ type: "done", result: undefined }]).offline).toBe(true);
    expect(run([{ type: "done", result: undefined }, { type: "done", result: ok({}) }])).toEqual(NO_REFUSAL);
  });
});
