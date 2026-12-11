import { describe, expect, it } from "vitest";
import { canContinueDraft } from "../components/draft-owner";

describe("canContinueDraft (S7)", () => {
  it("the creator continues their own draft", () => expect(canContinueDraft({ createdBy: "u1" }, "u1", false)).toBe(true));
  it("a seller does not continue another member's draft", () => expect(canContinueDraft({ createdBy: "u1" }, "u2", false)).toBe(false));
  it("a member who may cancel drafts continues another's", () => expect(canContinueDraft({ createdBy: "u1" }, "u2", true)).toBe(true));
  it("nobody signed in: no", () => expect(canContinueDraft({ createdBy: "u1" }, null, true)).toBe(false));
  it("a draft without a creator (quote conversion by a removed user): only who may cancel", () => {
    expect(canContinueDraft({ createdBy: null }, "u2", false)).toBe(false);
    expect(canContinueDraft({ createdBy: null }, "u2", true)).toBe(true);
  });
});
