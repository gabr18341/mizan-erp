import { describe, expect, it } from "vitest";
import { LABEL_LAYOUTS, applyOffset, cellOrigin, clampSkip, expandLabels, labelsPerPage, normalizeOffset, pageCountFor, paginateLabels, sheetMargins } from "../label-layout";

describe("label layouts", () => {
  it("supports two A4 sheets and two label-printer rolls", () => {
    expect(Object.keys(LABEL_LAYOUTS).sort()).toEqual(["a4-3x8", "a4-4x11", "roll-40x25", "roll-50x30"]);
  });
  it("sizes in millimetres", () => {
    expect(LABEL_LAYOUTS["a4-3x8"]).toMatchObject({ kind: "sheet", page: { w: 210, h: 297 }, label: { w: 70, h: 37 }, cols: 3, rows: 8 });
    expect(LABEL_LAYOUTS["a4-4x11"]).toMatchObject({ kind: "sheet", page: { w: 210, h: 297 }, label: { w: 48.5, h: 25.4 }, cols: 4, rows: 11 });
    expect(LABEL_LAYOUTS["roll-50x30"]).toMatchObject({ kind: "roll", page: { w: 50, h: 30 }, label: { w: 50, h: 30 }, cols: 1, rows: 1 });
    expect(LABEL_LAYOUTS["roll-40x25"]).toMatchObject({ kind: "roll", page: { w: 40, h: 25 }, label: { w: 40, h: 25 }, cols: 1, rows: 1 });
  });
  it("labels per page = cols x rows", () => {
    expect(labelsPerPage(LABEL_LAYOUTS["a4-3x8"])).toBe(24);
    expect(labelsPerPage(LABEL_LAYOUTS["a4-4x11"])).toBe(44);
    expect(labelsPerPage(LABEL_LAYOUTS["roll-50x30"])).toBe(1);
  });
  it.each(Object.entries(LABEL_LAYOUTS))("%s: the whole grid fits inside the page", (_id, l) => {
    const width = l.margin.left + l.cols * l.label.w + (l.cols - 1) * l.gap.x;
    const height = l.margin.top + l.rows * l.label.h + (l.rows - 1) * l.gap.y;
    expect(width).toBeLessThanOrEqual(l.page.w + 1e-9);
    expect(height).toBeLessThanOrEqual(l.page.h + 1e-9);
  });
  it("cell origins run left to right, then down, from the margins", () => {
    const l = LABEL_LAYOUTS["a4-3x8"];
    expect(cellOrigin(l, 0)).toEqual({ x: l.margin.left, y: l.margin.top });
    expect(cellOrigin(l, 1).x).toBeCloseTo(l.margin.left + l.label.w + l.gap.x);
    expect(cellOrigin(l, 3)).toEqual({ x: l.margin.left, y: l.margin.top + l.label.h + l.gap.y });
    expect(cellOrigin(l, 24)).toEqual(cellOrigin(l, 0)); // the next page starts again at the top left
  });
});

describe("expanding and paginating labels", () => {
  const e = (name: string, qty: number) => ({ name, qty });
  it("expands a quantity per entry into that many labels, in order", () => {
    expect(expandLabels([e("a", 2), e("b", 1)]).map((x) => x.name)).toEqual(["a", "a", "b"]);
    expect(expandLabels([e("a", 0), e("b", -3)])).toEqual([]);
  });
  it("caps one print at 1000 labels", () => {
    expect(expandLabels([e("a", 5000)])).toHaveLength(1000);
  });
  it("paginates into pages of labelsPerPage", () => {
    const labels = expandLabels([e("a", 30)]);
    const pages = paginateLabels(labels, LABEL_LAYOUTS["a4-3x8"]);
    expect(pages.map((p) => p.length)).toEqual([24, 6]);
  });
  it("a partly used sheet: skipping the first n cells leaves them empty on page one", () => {
    const labels = expandLabels([e("a", 3)]);
    const pages = paginateLabels(labels, LABEL_LAYOUTS["a4-3x8"], 22);
    expect(pages).toHaveLength(2);
    expect(pages[0].slice(0, 22).every((c) => c === null)).toBe(true);
    expect(pages[0].slice(22).map((c) => c?.name)).toEqual(["a", "a"]);
    expect(pages[1].map((c) => c?.name)).toEqual(["a"]);
  });
  it("a roll prints one label per page and ignores a skip", () => {
    const pages = paginateLabels(expandLabels([e("a", 3)]), LABEL_LAYOUTS["roll-50x30"], 5);
    expect(pages.map((p) => p.length)).toEqual([1, 1, 1]);
  });
  it("nothing to print gives no pages", () => {
    expect(paginateLabels([], LABEL_LAYOUTS["a4-3x8"])).toEqual([]);
  });
});

describe("sheet margins and printer offset (m-3)", () => {
  it("states the margins of the A4 sheets: 3x8 of 70x37 fills the width and leaves 0.5 mm above and below", () => {
    expect(sheetMargins(LABEL_LAYOUTS["a4-3x8"])).toEqual({ top: 0.5, bottom: 0.5, left: 0, right: 0 });
    expect(sheetMargins(LABEL_LAYOUTS["a4-4x11"])).toEqual({ top: 8.8, bottom: 8.8, left: 8, right: 8 });
  });
  it("a roll has no margins", () => {
    expect(sheetMargins(LABEL_LAYOUTS["roll-50x30"])).toEqual({ top: 0, bottom: 0, left: 0, right: 0 });
  });
  it("offset: positive top moves down, positive right moves the label left (x - right, x is measured from the left edge)", () => {
    expect(applyOffset({ x: 10, y: 20 }, { top: 2, right: 3 })).toEqual({ x: 7, y: 22 });
    expect(applyOffset({ x: 10, y: 20 }, { top: 0, right: 0 })).toEqual({ x: 10, y: 20 });
  });
  it("normalizeOffset reads text (Arabic digits too), clamps to +-10 mm and treats junk as 0", () => {
    expect(normalizeOffset({ top: "٢", right: "-3.5" })).toEqual({ top: 2, right: -3.5 });
    expect(normalizeOffset({ top: "99", right: "-99" })).toEqual({ top: 10, right: -10 });
    expect(normalizeOffset({ top: "abc", right: "" })).toEqual({ top: 0, right: 0 });
    // R41: an ASCII comma is refused (never read as a decimal or thousands separator); Arabic separators follow the numeral rules
    expect(normalizeOffset({ top: "1,5", right: "2,5" })).toEqual({ top: 0, right: 0 });
    expect(normalizeOffset({ top: "٣٫٥", right: "١٬٠" })).toEqual({ top: 3.5, right: 0 }); // R41a: «١٬٠» is not a 3-digit group
    expect(normalizeOffset({ top: "1.5.2", right: "1e1" })).toEqual({ top: 0, right: 0 }); // never guessed
    expect(normalizeOffset({ top: "\u200f-٢\u200f", right: "−1.5" })).toEqual({ top: -2, right: -1.5 });
  });
});

describe("skip and page count", () => {
  it("clampSkip keeps a sheet's skip inside 0..per-1 and ignores it on a roll", () => {
    expect(clampSkip(LABEL_LAYOUTS["a4-3x8"], 50)).toBe(23);
    expect(clampSkip(LABEL_LAYOUTS["a4-3x8"], -3)).toBe(0);
    expect(clampSkip(LABEL_LAYOUTS["a4-3x8"], 2.9)).toBe(2);
    expect(clampSkip(LABEL_LAYOUTS["roll-50x30"], 5)).toBe(0);
  });
  it("pageCountFor matches paginateLabels for every skip", () => {
    for (const id of ["a4-3x8", "roll-40x25"]) {
      for (const skip of [0, 5, 23, 50]) {
        for (const n of [0, 1, 5, 24, 30]) {
          const l = LABEL_LAYOUTS[id];
          expect(pageCountFor(n, l, skip), `${id} n=${n} skip=${skip}`).toBe(paginateLabels(Array(n).fill(1), l, skip).length);
        }
      }
    }
  });
});
