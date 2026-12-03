// Label sheet geometry (T003 Task 9a). Sizes in millimetres. The PRD only says "a label printer or A4 paper"; the supported sizes are
// the common ones: two A4 sheets (3x8 of 70x37, 4x11 of 48.5x25.4) and two label-printer rolls (50x30, 40x25), one label per page.

export type LabelLayout = {
  id: string;
  kind: "sheet" | "roll";
  page: { w: number; h: number };
  label: { w: number; h: number };
  cols: number;
  rows: number;
  margin: { top: number; left: number };
  gap: { x: number; y: number };
};

const sheet = (id: string, label: { w: number; h: number }, cols: number, rows: number): LabelLayout => ({
  id, kind: "sheet", page: { w: 210, h: 297 }, label, cols, rows,
  margin: { left: (210 - cols * label.w) / 2, top: (297 - rows * label.h) / 2 }, gap: { x: 0, y: 0 },
});
const roll = (id: string, w: number, h: number): LabelLayout => ({
  id, kind: "roll", page: { w, h }, label: { w, h }, cols: 1, rows: 1, margin: { top: 0, left: 0 }, gap: { x: 0, y: 0 },
});

export const LABEL_LAYOUTS: Record<string, LabelLayout> = {
  "a4-3x8": sheet("a4-3x8", { w: 70, h: 37 }, 3, 8),
  "a4-4x11": sheet("a4-4x11", { w: 48.5, h: 25.4 }, 4, 11),
  "roll-50x30": roll("roll-50x30", 50, 30),
  "roll-40x25": roll("roll-40x25", 40, 25),
};

export const MAX_LABELS_PER_PRINT = 1000;

export const labelsPerPage = (l: LabelLayout) => l.cols * l.rows;

/** Top-left corner (mm) of the cell at `index` (counted across pages: the next page starts again at the top left). */
export function cellOrigin(l: LabelLayout, index: number): { x: number; y: number } {
  const i = index % labelsPerPage(l);
  const col = i % l.cols;
  const row = Math.floor(i / l.cols);
  return { x: l.margin.left + col * (l.label.w + l.gap.x), y: l.margin.top + row * (l.label.h + l.gap.y) };
}

/** One label per unit of quantity, in order; non-positive quantities give none; at most MAX_LABELS_PER_PRINT in all. */
export function expandLabels<T extends { qty: number }>(entries: T[]): T[] {
  const out: T[] = [];
  for (const e of entries) {
    for (let i = 0; i < Math.floor(e.qty) && out.length < MAX_LABELS_PER_PRINT; i++) out.push(e);
  }
  return out;
}

/** Pages of cells; `skip` leaves the first cells of a partly used sheet empty (null). A roll prints one label per page and ignores `skip`. */
export function paginateLabels<T>(labels: T[], l: LabelLayout, skip = 0): (T | null)[][] {
  if (labels.length === 0) return [];
  const per = labelsPerPage(l);
  const lead = l.kind === "sheet" ? Math.max(0, Math.min(Math.floor(skip), per - 1)) : 0;
  const cells: (T | null)[] = [...Array<null>(lead).fill(null), ...labels];
  const pages: (T | null)[][] = [];
  for (let i = 0; i < cells.length; i += per) pages.push(cells.slice(i, i + per));
  return pages;
}

/** Empty space (mm) around the labels of a sheet. A roll has none. */
export function sheetMargins(l: LabelLayout): { top: number; bottom: number; left: number; right: number } {
  if (l.kind === "roll") return { top: 0, bottom: 0, left: 0, right: 0 };
  const right = l.page.w - l.margin.left - l.cols * l.label.w - (l.cols - 1) * l.gap.x;
  const bottom = l.page.h - l.margin.top - l.rows * l.label.h - (l.rows - 1) * l.gap.y;
  const r = (n: number) => Math.round(n * 100) / 100;
  return { top: r(l.margin.top), bottom: r(bottom), left: r(l.margin.left), right: r(right) };
}

export type PrinterOffset = { top: number; right: number };
export const NO_OFFSET: PrinterOffset = { top: 0, right: 0 };
const MAX_OFFSET_MM = 10;

/** Moves a label origin by the printer's own offset: positive `top` moves down, positive `right` moves the label toward the left edge (x - right). */
export function applyOffset(o: { x: number; y: number }, off: PrinterOffset): { x: number; y: number } {
  return { x: o.x - off.right, y: o.y + off.top };
}

// R41: Arabic-Indic and Persian digits are accepted, U+066C is stripped, U+066B and "." are the decimal point; an ASCII comma stays a comma
// (so the number is not valid and counts as 0): it is never guessed as a decimal or a thousands separator.
const LATIN = (t: string) => t.replace(/[\u0660-\u0669]/g, (d) => String(d.charCodeAt(0) - 0x660)).replace(/[\u06F0-\u06F9]/g, (d) => String(d.charCodeAt(0) - 0x6f0)).replace(/\u066C/g, "").replace(/\u066B/g, ".").replace(/\u2212/g, "-");

/** The offset a person typed (text, Arabic digits allowed) as numbers: junk is 0 and each value is kept within +-10 mm. */
export function normalizeOffset(raw: { top: string; right: string }): PrinterOffset {
  const num = (t: string) => {
    const n = Number(LATIN(t).trim());
    return Number.isFinite(n) && t.trim() !== "" ? Math.max(-MAX_OFFSET_MM, Math.min(MAX_OFFSET_MM, n)) : 0;
  };
  return { top: num(raw.top), right: num(raw.right) };
}

/** The first-sheet skip as the sheet will use it (0 on a roll, otherwise whole cells within the page). */
export function clampSkip(l: LabelLayout, skip: number): number {
  return l.kind === "sheet" ? Math.max(0, Math.min(Math.floor(Number(skip) || 0), labelsPerPage(l) - 1)) : 0;
}

/** Pages a print of `total` labels takes (same as paginateLabels(...).length). */
export function pageCountFor(total: number, l: LabelLayout, skip = 0): number {
  if (total <= 0) return 0;
  return Math.ceil((total + clampSkip(l, skip)) / labelsPerPage(l));
}
