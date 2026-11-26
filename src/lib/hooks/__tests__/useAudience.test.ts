import { describe, expect, it } from "vitest";
import { audienceFor } from "../useAudience";

describe("audienceFor", () => {
  it("maps accountant roles to the accountant UI and the rest to the merchant UI", () => {
    expect(audienceFor("accountant")).toBe("accountant");
    expect(audienceFor("external_accountant")).toBe("accountant");
    for (const r of ["owner", "cashier", "storekeeper", "branch_manager", "hr"]) {
      expect(audienceFor(r)).toBe("merchant");
    }
  });
});
