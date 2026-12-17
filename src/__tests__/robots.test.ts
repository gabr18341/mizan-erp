import { describe, expect, it } from "vitest";
import robots from "../app/robots";

describe("robots.txt", () => {
  it("disallows everything for every agent", () => {
    const r = robots();
    const rules = Array.isArray(r.rules) ? r.rules : [r.rules];
    expect(rules).toHaveLength(1);
    expect(rules[0]).toMatchObject({ userAgent: "*", disallow: "/" });
  });
});
