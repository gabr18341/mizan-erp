import { describe, expect, it } from "vitest";
import { nativeCloseAction } from "../dialog-model";

// R2-2: Chromium closes a modal <dialog> on the third Escape (and the Android back gesture closes it too) even when `cancel` is
// prevented. A dialog that must stay open (a request in flight) is therefore shown again from the native `close` event.
describe("nativeCloseAction", () => {
  it("a dismissible dialog just closes and tells the parent", () => {
    expect(nativeCloseAction(true)).toBe("close");
  });
  it("a dialog that must stay open is shown again and the parent is NOT told it closed", () => {
    expect(nativeCloseAction(false)).toBe("reopen");
  });
});
