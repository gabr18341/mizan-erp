import { describe, expect, it } from "vitest";
import { shownValue } from "../components/settings/settings-model";

// N-3: two settings changes in flight. Each control keeps its own asked value until the server's answer for IT arrives, so a page read
// that another change caused (which does not carry this one yet) never shows this control's old value.
describe("shownValue: one control's asked value against the server's", () => {
  it("nothing asked: the server's value", () => {
    expect(shownValue(true, undefined)).toBe(true);
  });
  it("in flight: the asked value, whatever the server says meanwhile", () => {
    expect(shownValue(true, { value: false, serverWas: true, inFlight: true })).toBe(false);
    expect(shownValue(false, { value: false, serverWas: true, inFlight: true })).toBe(false);
  });
  it("saved, but the page read so far is older (another control's refresh): still the asked value", () => {
    expect(shownValue(true, { value: false, serverWas: true, inFlight: false })).toBe(false);
  });
  it("saved, and the server's value moved: the server's value (its own refresh landed)", () => {
    expect(shownValue(false, { value: false, serverWas: true, inFlight: false })).toBe(false);
    // a later change by someone else is shown too
    expect(shownValue(true, { value: false, serverWas: false, inFlight: false })).toBe(true);
  });
});
