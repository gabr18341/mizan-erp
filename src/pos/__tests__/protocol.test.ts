import { describe, expect, it } from "vitest";
import { BLOCK_CODES, buildSyncBatch, matchResults, reviewCodesOf, STOP_CODES, syncCodeKey, takeBatch, WIPE_CODES } from "../protocol";
import type { OutboxDoc } from "../protocol";
import { isTillPage } from "../sw-cache-rule";

const row = (seq: number, kind: OutboxDoc["kind"] = "invoice", extra = ""): OutboxDoc =>
  ({ key: `k${seq}`, kind, seq, doc: { client_uuid: `u${seq}`, note: extra } as never });

describe("the pos_sync protocol (one place)", () => {
  it("MFA_REQUIRED (two-step on, a session without the code; migration 20270121000008) stops selling and keeps the device's cache", () => {
    expect(STOP_CODES.has("MFA_REQUIRED")).toBe(true);
    expect(BLOCK_CODES.has("MFA_REQUIRED")).toBe(true);
    expect(WIPE_CODES.has("MFA_REQUIRED")).toBe(false);
  });

  it("builds ONE ordered docs list {kind, seq, payload}; seq must strictly increase", () => {
    expect(buildSyncBatch([row(3), row(1, "shift"), row(2, "cash_movement")])).toEqual({
      docs: [
        { kind: "shift", seq: 1, payload: { client_uuid: "u1", note: "" } },
        { kind: "cash_movement", seq: 2, payload: { client_uuid: "u2", note: "" } },
        { kind: "invoice", seq: 3, payload: { client_uuid: "u3", note: "" } },
      ],
    });
    expect(() => buildSyncBatch([row(1), row(1)])).toThrow();
  });

  it("takes the head of the queue by count and by bytes, never fewer than one", () => {
    const rows = [row(1, "invoice", "x".repeat(400)), row(2, "invoice", "x".repeat(400)), row(3)];
    expect(takeBatch(rows, 50, 10_000)).toHaveLength(3);
    expect(takeBatch(rows, 2, 10_000)).toHaveLength(2);
    expect(takeBatch(rows, 50, 900)).toHaveLength(1);
    expect(takeBatch(rows, 50, 10)).toHaveLength(1);
  });

  it("matches answers by kind and seq", () => {
    const rows = [row(1, "shift"), row(2, "shift_close")];
    const m = matchResults(rows, { server_time: "t", results: [
      { kind: "shift_close", seq: 2, client_uuid: "u1", status: "posted" },
      { kind: "invoice", seq: 1, client_uuid: "u1", status: "posted" }, // wrong kind: not this row
    ] });
    expect(m.map((x) => x.row.key)).toEqual(["k2"]);
  });

  it("every code has a message key; an unknown code shows the generic text", () => {
    for (const c of ["TAX_UNEXPLAINED", "CASHIER_NOT_ALLOWED", "RATE_OUT_OF_RANGE", "SHIFT_UNKNOWN", "CLOCK_SKEW"]) expect(syncCodeKey(c)).toBe(c);
    expect(syncCodeKey("CASHIER_NOT_UPLOADER")).toBe("CASHIER_NOT_UPLOADER"); // back in the contract under O41 (20270113000012)
    expect(syncCodeKey(undefined)).toBe("other");
    // round 1 m7: a code that means "refused" or "posted" depending on the answer has its own posted text
    expect(syncCodeKey("TOTAL_MISMATCH")).toBe("TOTAL_MISMATCH");
    expect(syncCodeKey("TOTAL_MISMATCH", true)).toBe("TOTAL_MISMATCH_POSTED");
    expect(syncCodeKey("EXPIRED_BATCH", true)).toBe("EXPIRED_BATCH_POSTED");
    expect(syncCodeKey("SHIFT_UNKNOWN", true)).toBe("SHIFT_UNKNOWN");
  });

  it("the review codes of a posted document; warnings only are not reviews", () => {
    expect(reviewCodesOf({ status: "posted", warnings: [{ code: "SHIFT_UNKNOWN" }, { code: "CLOCK_SKEW" }, { code: "SHIFT_UNKNOWN" }] })).toEqual(["SHIFT_UNKNOWN"]);
    expect(reviewCodesOf({ status: "rejected", warnings: [{ code: "SHIFT_UNKNOWN" }] })).toEqual([]);
  });
});

describe("the service worker keeps only the till's own page (fix wave 3 item 9)", () => {
  const req = "https://app.test/pos/t1?company=c";
  it("never a redirect, an opaque redirect, an error or another page", () => {
    expect(isTillPage(req, { status: 200, type: "basic", redirected: false, url: "https://app.test/pos/t1?company=c" })).toBe(true);
    expect(isTillPage(req, { status: 200, type: "basic", redirected: true, url: "https://app.test/login" })).toBe(false);
    expect(isTillPage(req, { status: 0, type: "opaqueredirect", redirected: false, url: "" })).toBe(false);
    expect(isTillPage(req, { status: 200, type: "basic", redirected: false, url: "https://app.test/login?next=/pos/t1" })).toBe(false);
    expect(isTillPage(req, { status: 500, type: "basic", redirected: false, url: req })).toBe(false);
    expect(isTillPage(req, { status: 200, type: "opaque", redirected: false, url: "" })).toBe(false);
  });
});
