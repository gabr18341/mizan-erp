import { describe, expect, it } from "vitest";
import { ERROR_CODES } from "@/lib/actions/result";
import ar from "../ar.json";
import en from "../en.json";

const keys = (o: unknown, prefix = ""): string[] =>
  Object.entries(o as Record<string, unknown>).flatMap(([k, v]) =>
    typeof v === "object" && v !== null ? keys(v, `${prefix}${k}.`) : [`${prefix}${k}`],
  );

describe("messages", () => {
  it("ar and en have exactly the same keys", () => {
    expect(keys(en).sort()).toEqual(keys(ar).sort());
  });

  it("every ErrorCode has a human message in both languages", () => {
    for (const code of ERROR_CODES) {
      expect(ar.errors).toHaveProperty(code);
      expect(en.errors).toHaveProperty(code);
    }
  });

  it("merchant error text has no accounting jargon (design system voice)", () => {
    for (const msg of Object.values(ar.errors)) {
      if (typeof msg === "string") expect(msg).not.toMatch(/مدين|دائن|ترحيل/);
    }
  });

  it("has a role name for every invitable role", () => {
    for (const role of ["owner", "branch_manager", "cashier", "storekeeper", "accountant", "external_accountant", "hr"]) {
      expect(ar.roles).toHaveProperty(role);
    }
  });

  it("one wording for one rule: the quantity field's whole-number message is the server's fraction_not_allowed (minor 13)", () => {
    expect(ar.ui.quantity.whole).toBe(ar.errors.field.fraction_not_allowed);
    expect(en.ui.quantity.whole).toBe(en.errors.field.fraction_not_allowed);
  });
});
