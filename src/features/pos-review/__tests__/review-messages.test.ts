import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { fail, ok } from "@/lib/actions/result";
import { REJECT_CODES, REVIEW_CODES, SALES_WARNING_CODES } from "@/pos/protocol";
import { codeText, deviceNumber, heldPermissions, isNotOpen, objectionSentences, outcomeKey, outcomeTone, personText, resolveMessage, retryWarningCodes } from "../components/review-messages";

// A translator over the real catalog (next-intl's `has` + ICU-less interpolation is enough for these sentences).
function tr(messages: unknown, ns: string) {
  const root = ns.split(".").reduce((o: unknown, k) => (o as Record<string, unknown>)?.[k], messages) as Record<string, unknown>;
  const get = (key: string) => key.split(".").reduce((o: unknown, k) => (o as Record<string, unknown> | undefined)?.[k], root);
  const t = (key: string, values: Record<string, string | number> = {}) => {
    const v = get(key);
    if (typeof v !== "string") throw new Error(`missing ${ns}.${key}`);
    return v.replace(/\{(\w+)\}/g, (_, k: string) => String(values[k] ?? `{${k}}`));
  };
  t.has = (key: string) => typeof get(key) === "string";
  return t;
}

for (const [lang, m] of [["ar", ar], ["en", en]] as const) {
  const tc = tr(m, "pos.sync.codes");
  const t = tr(m, "sales.posReview");
  const te = tr(m, "errors");
  const roles = tr(m, "roles");

  describe(`the board's sentences (${lang})`, () => {
    it("the sales warnings of a retried invoice have their own sentence (final wave S3)", () => {
      for (const c of SALES_WARNING_CODES) expect(codeText(tc, c, true)).not.toBe(tc("other"));
    });

    it("every code the server stores on an issue has its own sentence, never the raw code or the generic one", () => {
      for (const c of REJECT_CODES) expect(codeText(tc, c, false)).not.toBe(tc("other"));
      for (const c of REVIEW_CODES) expect(codeText(tc, c, true)).not.toBe(tc("other"));
      expect(codeText(tc, "TOTAL_MISMATCH", true)).toBe(tc("TOTAL_MISMATCH_POSTED"));
      expect(codeText(tc, "SOMETHING_NEW", false)).toBe(tc("other"));
    });

    it("a refused document's field errors are said with their line", () => {
      const s = objectionSentences(tc, t, te, "rejected", ["VALIDATION_FAILED"], { errors: [{ field: "qty", code: "invalid", line: 2 }] });
      expect(s[0]).toBe(tc("VALIDATION_FAILED"));
      expect(s[1]).toContain("2");
      expect(s.join(" ")).not.toMatch(/\bqty\b|invalid/);
    });

    it("maps every answer sync_issue_resolve can give to a sentence", () => {
      const field = (f: string, c: string) => resolveMessage(t, te, tc, fail("VALIDATION_FAILED", { errors: [{ field: f, code: c }] }));
      for (const [f, c] of [["action", "invalid"], ["action", "not_retryable"], ["action", "not_discardable"], ["action", "not_applicable"], ["issue_id", "not_open"], ["reason", "required"], ["reason", "invalid"], ["payload", "invalid"], ["payload", "edit_not_allowed"]]) {
        expect(field(f, c)).toBe(t(`errors.${f}.${c}`));
      }
      for (const code of ["NOT_FOUND", "INSUFFICIENT_PERMISSION", "BRANCH_OUT_OF_SCOPE", "NOT_A_MEMBER", "NOT_AUTHENTICATED", "SUBSCRIPTION_READ_ONLY",
        "INSUFFICIENT_STOCK", "EXPIRED_BATCH", "PERIOD_CLOSED", "BATCH_REQUIRED", "INSUFFICIENT_BATCH_QTY", "CREDIT_LIMIT_EXCEEDED", "APPROVAL_REQUIRED", "RATE_LIMITED", "UNKNOWN"] as const) {
        expect(resolveMessage(t, te, tc, fail(code))).toBe(te(code));
      }
      for (const c of ["CASHIER_NOT_ALLOWED", "TOTAL_MISMATCH", "TAX_UNEXPLAINED", "CLIENT_UUID_CONFLICT", "DUPLICATE_NUMBER"]) {
        expect(resolveMessage(t, te, tc, fail("VALIDATION_FAILED", { doc_code: c }))).toBe(tc(c));
      }
      // NEGATIVE_STOCK_SOLD (nav N3, the N5 contract): accepting also needs inventory.adjust; said with who can
      expect(resolveMessage(t, te, tc, fail("INSUFFICIENT_PERMISSION", { permission: "inventory.adjust" }))).toBe(t("errors.acceptNeedsAdjust"));
      expect(t("perm.stockAdjust")).not.toBe("perm.stockAdjust");
      expect(resolveMessage(t, te, tc, undefined)).toBe(te("network"));
      expect(resolveMessage(t, te, tc, ok({}))).toBeNull();
    });

    it("every resolution has its own label (round 1, I-1)", () => {
      for (const r of ["retry", "discard", "reviewed", "attached", "superseded"]) expect(t(outcomeKey({ resolution: r, status: "resolved" }))).toBe(t(`resolution.${r}`));
      expect(t(outcomeKey({ resolution: null, status: "open" }))).toBe(t("status.open"));
    });

    it("names people by e-mail, else role", () => {
      expect(personText({ m1: { email: "a@example.com", role: "owner" }, m2: { email: null, role: "branch_manager" } }, "m2", roles)).toBe(roles("branch_manager"));
      expect(personText({}, "m9", roles)).toBe("—");
    });
  });
}

describe("helpers", () => {
  it("an approved review is never painted as cancelled; only a discarded rejected document is (round 1, I-1)", () => {
    expect(outcomeTone({ resolution: "reviewed", status: "resolved" })).toBe("posted");
    expect(outcomeTone({ resolution: "attached", status: "resolved" })).toBe("posted");
    expect(outcomeTone({ resolution: "retry", status: "resolved" })).toBe("posted");
    expect(outcomeTone({ resolution: "discard", status: "discarded" })).toBe("cancelled");
    // replaced by the cashier's own close (N6 rule F): never shown as posted
    expect(outcomeTone({ resolution: "superseded", status: "resolved" })).toBe("cancelled");
    expect(outcomeTone({ resolution: null, status: "open" })).toBe("draft");
  });
  it("a device amount that is not a clean number is kept raw, never 0, never rounded (round 1, I-2)", () => {
    expect(deviceNumber("5000")).toEqual({ kind: "ok", value: "5000" });
    expect(deviceNumber("10.5")).toEqual({ kind: "ok", value: "10.5" });
    expect(deviceNumber(2500)).toEqual({ kind: "ok", value: "2500" });
    expect(deviceNumber("5000O")).toEqual({ kind: "raw", raw: "5000O" });
    expect(deviceNumber("1,500")).toEqual({ kind: "raw", raw: "1,500" });
    expect(deviceNumber(" ")).toEqual({ kind: "raw", raw: " " });
    expect(deviceNumber("10.005")).toEqual({ kind: "raw", raw: "10.005" });
    expect(deviceNumber("1.125", 3)).toEqual({ kind: "ok", value: "1.125" });
    expect(deviceNumber({ a: 1 })).toEqual({ kind: "raw", raw: '{"a":1}' });
    expect(deviceNumber(Number.NaN)).toEqual({ kind: "raw", raw: "NaN" });
    expect(deviceNumber(null)).toEqual({ kind: "none" });
    expect(deviceNumber("")).toEqual({ kind: "none" });
  });
  it("knows an issue someone else closed meanwhile", () => {
    expect(isNotOpen(fail("VALIDATION_FAILED", { errors: [{ field: "issue_id", code: "not_open" }] }))).toBe(true);
    expect(isNotOpen(fail("NOT_FOUND"))).toBe(false);
  });
  it("turns the shell's hints into the RPC's permission keys", () => {
    expect(heldPermissions({ posSyncResolve: true, discountApprove: true })).toEqual(["pos.sync.resolve", "sales.discount.approve"]);
    expect(heldPermissions({})).toEqual([]);
    expect(heldPermissions({ posSyncResolve: true, stockAdjust: true })).toEqual(["pos.sync.resolve", "inventory.adjust"]);
  });
});

describe("the warnings said after a retry (final wave S3)", () => {
  it("lists each code once and leaves the review codes to the review alert", () => {
    expect(retryWarningCodes(["RATE_STALE", "DISCOUNT_UNAPPROVED", "RATE_STALE", "NEGATIVE_STOCK", "TOTAL_MISMATCH", null, 5], { costView: true }))
      .toEqual(["RATE_STALE", "NEGATIVE_STOCK"]);
  });
  it("ZERO_COST only for a member with inventory.cost.view", () => {
    expect(retryWarningCodes(["PRICE_RATE_CHANGED", "ZERO_COST"], { costView: false })).toEqual(["PRICE_RATE_CHANGED"]);
    expect(retryWarningCodes(["PRICE_RATE_CHANGED", "ZERO_COST"], { costView: true })).toEqual(["PRICE_RATE_CHANGED", "ZERO_COST"]);
  });
});
