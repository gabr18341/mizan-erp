"use client";

import { useEffect } from "react";
import { QUIET_ZONE_MODULES, barcodeModules } from "@/lib/inventory/barcode-encode";
import { LABEL_LAYOUTS, NO_OFFSET, applyOffset, cellOrigin, labelsPerPage, paginateLabels } from "@/lib/inventory/label-layout";
import type { LabelLayout, PrinterOffset } from "@/lib/inventory/label-layout";

export type LabelData = {
  /** What the barcode encodes (the unit's first barcode, else the item code). */
  value: string;
  code: string;
  name: string;
  unitName: string;
  /** Price text as the server computed it (already formatted), or null. */
  price: string | null;
  currency: string;
};

/** One barcode as SVG rectangles (runs of bars merged into one path). Always left-to-right, whatever the page direction. */
function Bars({ value }: { value: string }) {
  const enc = barcodeModules(value);
  if (!enc) return null;
  const { modules } = enc;
  let d = "";
  for (let i = 0; i < modules.length; ) {
    if (modules[i] === 0) { i++; continue; }
    let j = i;
    while (j < modules.length && modules[j] === 1) j++;
    d += `M${i} 0h${j - i}v1h-${j - i}z`;
    i = j;
  }
  return (
    <svg className="mz-label__bars" viewBox={`${-QUIET_ZONE_MODULES} 0 ${modules.length + 2 * QUIET_ZONE_MODULES} 1`} preserveAspectRatio="none" role="img" aria-label={value}>
      <path d={d} fill="#000" />
    </svg>
  );
}

/** The class the labels page puts on <html> while its sheet is mounted: the label print rules in app.css key off it (C3-1). */
export const PRINT_LABELS_CLASS = "mz-print-labels";

/**
 * The printable sheet: pages of the chosen layout, each label placed by millimetres. Printing uses the page rules injected below
 * (@page size of the layout, no margins). With `printable` the sheet is what the page prints: on mount it puts PRINT_LABELS_CLASS on
 * <html> (removed on unmount), and the print CSS then hides everything else and shows the sheet alone. Works without :has().
 */
export default function LabelSheet({ layout, labels, skip = 0, offset = NO_OFFSET, printable = false }: {
  layout: LabelLayout; labels: LabelData[]; skip?: number; offset?: PrinterOffset; printable?: boolean;
}) {
  useEffect(() => {
    if (!printable) return;
    const root = document.documentElement;
    root.classList.add(PRINT_LABELS_CLASS);
    return () => root.classList.remove(PRINT_LABELS_CLASS);
  }, [printable]);
  const pages = paginateLabels(labels, layout, skip);
  const small = layout.label.h < 30;
  return (
    <div className="mz-label-sheet" data-testid="label-sheet" data-layout={layout.id} data-pages={pages.length}>
      <style>{`@media print { @page { size: ${layout.page.w}mm ${layout.page.h}mm; margin: 0; } }`}</style>
      {pages.map((cells, p) => (
        <section className="mz-label-page" key={p} style={{ width: `${layout.page.w}mm`, height: `${layout.page.h}mm` }} aria-label={`${p + 1}`}>
          {cells.map((cell, i) => {
            if (!cell) return null;
            const o = applyOffset(cellOrigin(layout, i), layout.kind === "sheet" ? offset : NO_OFFSET);
            return (
              <div
                className={`mz-label${small ? " mz-label--small" : ""}`}
                data-testid="label"
                key={i}
                style={{ left: `${o.x}mm`, top: `${o.y}mm`, width: `${layout.label.w}mm`, height: `${layout.label.h}mm` }}
              >
                <div className="mz-label__name">{cell.name}</div>
                <div className="mz-label__row">
                  <span className="mz-label__unit">{cell.unitName}</span>
                  {cell.price !== null ? <bdi className="mz-label__price" dir="ltr">{cell.price} {cell.currency}</bdi> : null}
                </div>
                <Bars value={cell.value} />
                <bdi className="mz-label__code" dir="ltr">{cell.value}</bdi>
              </div>
            );
          })}
        </section>
      ))}
    </div>
  );
}

export { LABEL_LAYOUTS, labelsPerPage };
