import { describe, expect, it } from "vitest";
import { scanMayTakeFocus } from "../components/scan-focus";

const scan = { id: "scan" };
const card = { id: "card" };
const qty = { id: "qty" };
const base = { force: false, touch: false, scan };

describe("scanMayTakeFocus: the delayed return to the scan field (CI, review I3)", () => {
  it("a mouse click on a card: back to the scan field while nothing else took the focus", () => {
    expect(scanMayTakeFocus({ ...base, from: card, now: card, nowTakesText: false })).toBe(true);
    expect(scanMayTakeFocus({ ...base, from: card, now: null, nowTakesText: false })).toBe(true);
  });

  it("the cashier clicked into the new line's quantity before it ran: the focus stays there (the typed quantity is not sent to the search)", () => {
    expect(scanMayTakeFocus({ ...base, from: card, now: qty, nowTakesText: true })).toBe(false);
  });

  it("Enter in a quantity field still sends the focus back to the scan field (the same field, or the re-drawn one gone)", () => {
    expect(scanMayTakeFocus({ ...base, from: qty, now: qty, nowTakesText: true })).toBe(true);
    expect(scanMayTakeFocus({ ...base, from: qty, now: null, nowTakesText: false })).toBe(true);
  });

  it("already in the scan field: fine; F1 (force) always; after a touch never", () => {
    expect(scanMayTakeFocus({ ...base, from: card, now: scan, nowTakesText: true })).toBe(true);
    expect(scanMayTakeFocus({ ...base, force: true, from: card, now: qty, nowTakesText: true })).toBe(true);
    expect(scanMayTakeFocus({ ...base, touch: true, from: card, now: card, nowTakesText: false })).toBe(false);
  });
});
