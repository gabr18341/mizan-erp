import { describe, expect, it } from "vitest";
import { parseCodeSent } from "../invite-code";

const now = 1_800_000_000_000;
const raw = (o: object = {}) => JSON.stringify({ email: "Sara@example.test", name: "سارة", before: false, at: now, ...o });
const read = (r: string | null, at = now) => parseCodeSent(r, "sara@example.test", at);

describe("what a tab remembers of the code it asked for", () => {
  it("for that e-mail only, for the hour a code lives; a clock set back does not keep it for ever", () => {
    expect(read(raw(), now + 1000)).toMatchObject({ name: "سارة", before: false });
    expect(parseCodeSent(raw(), "other@example.test", now)).toBeNull();
    expect(read(raw(), now + 3600_000)).toBeNull();
    expect(read(raw(), now - 3600_000)).toBeNull();
    expect(read(raw({ before: true }))?.before).toBe(true);
  });
  it("anything that is not one is none", () => {
    for (const bad of [null, "", "{", "null", "[]", raw({ email: 1 }), raw({ name: null }), raw({ at: "x" })]) expect(read(bad), String(bad)).toBeNull();
  });
});
