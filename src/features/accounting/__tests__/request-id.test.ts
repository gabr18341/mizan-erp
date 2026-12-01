import { describe, expect, it, vi } from "vitest";

// The hook only keeps a ref; outside React a plain object stands in for it.
vi.mock("react", () => ({ useRef: <T>(v: T) => ({ current: v }) }));

import { attemptSignature, isRequestConflict, useRequestId } from "../components/request-id";

const B = "22222222-2222-4222-8222-222222222222";
const K = "33333333-3333-4333-8333-333333333333";

describe("attemptSignature", () => {
  it("compares the amount as a number, ids trimmed and the date", () => {
    const base = attemptSignature({ amount: "100", ids: [K, B] });
    expect(attemptSignature({ amount: "100.00", ids: [K, B] })).toBe(base);
    expect(attemptSignature({ amount: "١٠٠", ids: [` ${K} `, B] })).toBe(base);
    expect(attemptSignature({ amount: "1,000.0", ids: [K, B] })).toBe(attemptSignature({ amount: "1000", ids: [K, B] }));
    expect(attemptSignature({ amount: "100.5", ids: [K, B] })).not.toBe(base);
    expect(attemptSignature({ amount: "100", ids: [B, K] })).not.toBe(base);
    expect(attemptSignature({ amount: "100", ids: [K, B], date: "2026-12-01" })).not.toBe(base);
    expect(attemptSignature({ amount: "100", ids: [K, B], type: "payment" }))
      .not.toBe(attemptSignature({ amount: "100", ids: [K, B], type: "receipt" }));
  });

  it("an unparsable amount stays as typed", () => {
    expect(attemptSignature({ amount: " abc " })).toBe(attemptSignature({ amount: "abc" }));
  });
});

describe("useRequestId", () => {
  it("keeps one key for the same content, also after a change and a change back", () => {
    const r = useRequestId();
    const a = attemptSignature({ amount: "100", ids: [K, B] });
    const b = attemptSignature({ amount: "200", ids: [K, B] });
    const k1 = r.forAttempt(a);
    expect(r.forAttempt(attemptSignature({ amount: "100.00", ids: [K, B] }))).toBe(k1);
    const k2 = r.forAttempt(b);
    expect(k2).not.toBe(k1);
    expect(r.forAttempt(a)).toBe(k1);
    expect(k1).toMatch(/^[0-9a-f-]{36}$/);
  });

  it("reset gives fresh keys", () => {
    const r = useRequestId();
    const k1 = r.forAttempt("x");
    r.reset();
    expect(r.forAttempt("x")).not.toBe(k1);
  });
});

describe("isRequestConflict", () => {
  it("is true only for the request_id conflict of a failed result", () => {
    expect(isRequestConflict({ ok: false, detail: { errors: [{ field: "request_id", code: "conflict" }] } })).toBe(true);
    expect(isRequestConflict({ ok: false, detail: { errors: [{ field: "exchange_rate", code: "conflict" }] } })).toBe(false);
    expect(isRequestConflict({ ok: false, detail: { errors: [{ field: "request_id", code: "invalid" }] } })).toBe(false);
    expect(isRequestConflict({ ok: false })).toBe(false);
    expect(isRequestConflict({ ok: true })).toBe(false);
    expect(isRequestConflict(undefined)).toBe(false);
  });
});
