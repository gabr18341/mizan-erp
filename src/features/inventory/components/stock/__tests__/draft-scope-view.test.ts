import { describe, expect, it } from "vitest";
import { outOfView } from "../draft-scope-ctx";

// fix/topbar-sticky: the saved draft's status line is brought into view when it is not; under the sticky desktop bar is not in view. The room the bar
// takes is the root's scroll padding (app.css), «auto» where there is no bar (the phone), so nothing changes there.
describe("the status line is out of view", () => {
  it("above the window, below it, or under the sticky bar", () => {
    expect(outOfView({ top: -1, bottom: 20 }, 700, "auto")).toBe(true);
    expect(outOfView({ top: 690, bottom: 710 }, 700, "72px")).toBe(true);
    expect(outOfView({ top: 10, bottom: 34 }, 700, "72px")).toBe(true);
  });
  it("not where it can be read", () => {
    expect(outOfView({ top: 72, bottom: 96 }, 700, "72px")).toBe(false);
    expect(outOfView({ top: 10, bottom: 34 }, 700, "auto")).toBe(false);
  });
});
