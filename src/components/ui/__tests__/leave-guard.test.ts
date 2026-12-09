import { describe, expect, it } from "vitest";
import { leaveTarget } from "../leave-guard-model";

const click = { defaultPrevented: false, button: 0, metaKey: false, ctrlKey: false, shiftKey: false, altKey: false };
const here = "https://app.example/c1/inventory/transfers/t1?branch=b1";
const link = (href: string, extra: Partial<{ target: string; download: boolean }> = {}) => ({ href, target: "", download: false, ...extra });

describe("leaveTarget (I3): which clicks leave an edited draft", () => {
  it("a link to another page of the app leaves, with path, query and hash for the router", () => {
    expect(leaveTarget(click, link("https://app.example/c1/inventory/transfers"), here)).toBe("/c1/inventory/transfers");
    expect(leaveTarget(click, link("https://app.example/c1/inventory?branch=b1#x"), here)).toBe("/c1/inventory?branch=b1#x");
  });
  it("the same page (or only its #hash) is not a leave", () => {
    expect(leaveTarget(click, link("https://app.example/c1/inventory/transfers/t1?branch=b1"), here)).toBeNull();
    expect(leaveTarget(click, link("https://app.example/c1/inventory/transfers/t1?branch=b1#lines"), here)).toBeNull();
  });
  it("the same path with another query is a leave (another branch, another page of a list)", () => {
    expect(leaveTarget(click, link("https://app.example/c1/inventory/transfers/t1?branch=b2"), here)).toBe("/c1/inventory/transfers/t1?branch=b2");
  });
  it("a new tab, a download, another window, another mouse button, a handled click or another origin is left alone", () => {
    expect(leaveTarget({ ...click, ctrlKey: true }, link("https://app.example/x"), here)).toBeNull();
    expect(leaveTarget({ ...click, metaKey: true }, link("https://app.example/x"), here)).toBeNull();
    expect(leaveTarget({ ...click, shiftKey: true }, link("https://app.example/x"), here)).toBeNull();
    expect(leaveTarget({ ...click, button: 1 }, link("https://app.example/x"), here)).toBeNull();
    expect(leaveTarget({ ...click, defaultPrevented: true }, link("https://app.example/x"), here)).toBeNull();
    expect(leaveTarget(click, link("https://app.example/x", { download: true }), here)).toBeNull();
    expect(leaveTarget(click, link("https://app.example/x", { target: "_blank" }), here)).toBeNull();
    expect(leaveTarget(click, link("https://other.example/x"), here)).toBeNull();
  });
  it("an unparsable address is not a leave", () => {
    expect(leaveTarget(click, link("not a url"), here)).toBeNull();
  });
});
