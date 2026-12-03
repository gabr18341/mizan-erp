import { describe, expect, it } from "vitest";
import { LABEL_LAYOUTS, cellOrigin, expandLabels, labelsPerPage, paginateLabels } from "../label-layout";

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
