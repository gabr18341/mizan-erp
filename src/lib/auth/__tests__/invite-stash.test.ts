import { describe, expect, it } from "vitest";
import { parseStash } from "../invite-stash";

const T = "A".repeat(43);
const now = 1_800_000_000_000;
const raw = (o: object) => JSON.stringify({ token: T, email: "a@example.com", signup: true, at: now, ...o });

describe("the invitation this browser is in the middle of", () => {
  it("is kept for a day and no longer; a clock set back does not keep it for ever", () => {
    expect(parseStash(raw({}), now + 1000)).toEqual({ token: T, email: "a@example.com", signup: true, at: now });
    expect(parseStash(raw({}), now + 25 * 3600_000)).toBeNull();
    expect(parseStash(raw({}), now - 3600_000)).toBeNull();
  });
  it("anything that is not one is none", () => {
    for (const bad of [null, "", "{", "null", "[]", raw({ token: "x" }), raw({ email: 1 }), raw({ at: "x" })]) expect(parseStash(bad, now), String(bad)).toBeNull();
    expect(parseStash(raw({ signup: "yes" }), now)?.signup).toBe(false);
  });
});
