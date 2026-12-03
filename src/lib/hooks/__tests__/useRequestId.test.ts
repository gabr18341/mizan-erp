import { describe, expect, it, vi } from "vitest";

vi.mock("react", () => ({ useRef: <T>(v: T) => ({ current: v }) }));

import { isRequestConflict, useRequestId } from "../useRequestId";
import * as accounting from "@/features/accounting/components/request-id";

describe("useRequestId lives in a decimal-free shared hook (accounting re-exports it)", () => {
  it("keeps one key per content until reset", () => {
    const r = useRequestId();
    const a = r.forAttempt("x");
    expect(r.forAttempt("x")).toBe(a);
    expect(r.forAttempt("y")).not.toBe(a);
    r.reset();
    expect(r.forAttempt("x")).not.toBe(a);
  });
  it("recognises the request-id conflict", () => {
    expect(isRequestConflict({ ok: false, detail: { errors: [{ field: "request_id", code: "conflict" }] } })).toBe(true);
    expect(isRequestConflict({ ok: true })).toBe(false);
  });
  it("the accounting module exports the same functions", () => {
    expect(accounting.useRequestId).toBe(useRequestId);
    expect(accounting.isRequestConflict).toBe(isRequestConflict);
  });
});
