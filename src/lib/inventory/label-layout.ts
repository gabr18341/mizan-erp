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
