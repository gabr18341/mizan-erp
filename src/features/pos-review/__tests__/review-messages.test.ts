import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { fail, ok } from "@/lib/actions/result";
import { REJECT_CODES, REVIEW_CODES } from "@/pos/protocol";
import { codeText, heldPermissions, isNotOpen, objectionSentences, personText, resolveMessage } from "../components/review-messages";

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
      for (const [f, c] of [["action", "invalid"], ["action", "not_retryable"], ["issue_id", "not_open"], ["reason", "required"], ["reason", "invalid"], ["payload", "invalid"], ["payload", "edit_not_allowed"]]) {
        expect(field(f, c)).toBe(t(`errors.${f}.${c}`));
      }
      for (const code of ["NOT_FOUND", "INSUFFICIENT_PERMISSION", "BRANCH_OUT_OF_SCOPE", "NOT_A_MEMBER", "NOT_AUTHENTICATED", "SUBSCRIPTION_READ_ONLY",
        "INSUFFICIENT_STOCK", "EXPIRED_BATCH", "PERIOD_CLOSED", "BATCH_REQUIRED", "INSUFFICIENT_BATCH_QTY", "CREDIT_LIMIT_EXCEEDED", "APPROVAL_REQUIRED", "RATE_LIMITED", "UNKNOWN"] as const) {
        expect(resolveMessage(t, te, tc, fail(code))).toBe(te(code));
      }
      for (const c of ["CASHIER_NOT_ALLOWED", "TOTAL_MISMATCH", "TAX_UNEXPLAINED", "CLIENT_UUID_CONFLICT", "DUPLICATE_NUMBER"]) {
        expect(resolveMessage(t, te, tc, fail("VALIDATION_FAILED", { doc_code: c }))).toBe(tc(c));
      }
      expect(resolveMessage(t, te, tc, undefined)).toBe(te("network"));
      expect(resolveMessage(t, te, tc, ok({}))).toBeNull();
    });

    it("names people by e-mail, else role", () => {
      expect(personText({ m1: { email: "a@x.sd", role: "owner" }, m2: { email: null, role: "branch_manager" } }, "m2", roles)).toBe(roles("branch_manager"));
      expect(personText({}, "m9", roles)).toBe("—");
    });
  });
}

describe("helpers", () => {
  it("knows an issue someone else closed meanwhile", () => {
    expect(isNotOpen(fail("VALIDATION_FAILED", { errors: [{ field: "issue_id", code: "not_open" }] }))).toBe(true);
    expect(isNotOpen(fail("NOT_FOUND"))).toBe(false);
  });
  it("turns the shell's hints into the RPC's permission keys", () => {
    expect(heldPermissions({ posSyncResolve: true, discountApprove: true })).toEqual(["pos.sync.resolve", "sales.discount.approve"]);
    expect(heldPermissions({})).toEqual([]);
  });
});
