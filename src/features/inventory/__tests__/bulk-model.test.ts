import { describe, expect, it } from "vitest";
import type { ActionResult } from "@/lib/actions/result";
import { afterApply, classifyBulk, bulkReviewHref } from "../components/bulk-model";

const ok = (data: unknown): ActionResult<unknown> => ({ ok: true, data, warnings: [] });
const fail = (code: string, detail?: unknown) => ({ ok: false, code, detail }) as ActionResult<unknown>;

describe("classifyBulk: what a bulk apply answer means", () => {
  it("applied, with the server's count", () => {
    expect(classifyBulk(ok({ updated: 38 }))).toEqual({ kind: "applied", updated: 38 });
    expect(classifyBulk(ok({ updated: "5" }))).toEqual({ kind: "applied", updated: 5 });
    expect(classifyBulk(ok(null))).toEqual({ kind: "applied", updated: 0 });
  });
  it("a refusal the server named is a refusal: nothing was written", () => {
    for (const code of ["RATE_LIMITED", "INSUFFICIENT_PERMISSION", "VALIDATION_FAILED", "SUBSCRIPTION_READ_ONLY", "NOT_FOUND", "NOT_A_MEMBER"]) {
      expect(classifyBulk(fail(code))).toEqual({ kind: "refused", code });
    }
  });
  it("no answer at all (network, timeout after sending) is unknown: the update may have been applied", () => {
    expect(classifyBulk(undefined)).toEqual({ kind: "unknown" });
  });
  it("UNKNOWN from the server is unknown too, never a refusal", () => {
    expect(classifyBulk(fail("UNKNOWN"))).toEqual({ kind: "unknown" });
  });
});

describe("afterApply: where the dialog goes next (never silently back to the edit step)", () => {
  it("applied closes the dialog and reports the count", () => {
    expect(afterApply({ kind: "applied", updated: 3 })).toEqual({ step: "done", close: true, updated: 3, applyDisabled: true, notice: null, keepKey: false });
  });
  it("a refusal stays on the confirmation with the server's message, apply stays possible", () => {
    expect(afterApply({ kind: "refused", code: "RATE_LIMITED" })).toEqual({ step: "confirm", close: false, applyDisabled: false, notice: "refused", keepKey: false });
  });
  it("an unknown outcome stays on the confirmation, says it may have been applied, and offers a SAFE retry with the same request id (R40)", () => {
    expect(afterApply({ kind: "unknown" })).toEqual({ step: "confirm", close: false, applyDisabled: false, notice: "uncertain", keepKey: true });
  });
  it("a replayed answer (the retry found the first update) is that update, with its count", () => {
    expect(classifyBulk(ok({ updated: 7, replayed: true }))).toEqual({ kind: "applied", updated: 7 });
  });
  it("a refused RETRY keeps the id (the first apply's outcome is still unknown); a conflict does not", () => {
    expect(afterApply({ kind: "refused", code: "RATE_LIMITED" }, true)).toMatchObject({ notice: "refused", keepKey: true, applyDisabled: false });
    expect(afterApply(classifyBulk(fail("VALIDATION_FAILED", { errors: [{ field: "request_id", code: "conflict" }] })), true)).toMatchObject({ keepKey: false });
    expect(classifyBulk(fail("VALIDATION_FAILED", { errors: [{ field: "request_id", code: "conflict" }] }))).toEqual({ kind: "refused", code: "VALIDATION_FAILED", conflict: true });
  });
  it("a request-id conflict is a refusal: the next confirmation gets a new id", () => {
    expect(afterApply(classifyBulk(fail("VALIDATION_FAILED", { errors: [{ field: "request_id", code: "conflict" }] })))).toMatchObject({ notice: "refused", keepKey: false });
  });
  it("no outcome ever returns to the edit step", () => {
    for (const o of [{ kind: "applied", updated: 1 }, { kind: "refused", code: "X" }, { kind: "unknown" }] as const) {
      expect(afterApply(o).step).not.toBe("edit");
    }
  });
});

describe("bulkReviewHref: the link to the affected prices", () => {
  it("opens the items list, narrowed to the category when the update had one", () => {
    expect(bulkReviewHref("c1")).toBe("/c1/inventory/items");
    expect(bulkReviewHref("c1", "cat9")).toBe("/c1/inventory/items?category=cat9");
  });
});
