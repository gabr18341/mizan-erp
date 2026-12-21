"use client";

import { Button } from "./Button";
import { usePrintScope } from "./use-print-scope";

/** The papers of a printed document (unified printing): a document is A4 portrait, a report or statement A4 landscape. */
export type Paper = "a4" | "a4-landscape";
export const PAPER_CSS: Record<Paper, string> = {
  a4: "size: A4 portrait; margin: 14mm 14mm 16mm;",
  "a4-landscape": "size: A4 landscape; margin: 12mm 12mm 14mm;",
};
/** The page rule of a printed report: A4 landscape with a margin (a wide table fits). */
export const REPORT_PAGE_CSS = PAPER_CSS["a4-landscape"];
export const PRINT_REPORT_CLASS = "mz-print-report";
/** A page whose printed document (PrintDocument) prints alone: the page's own screen is not printed. */
export const PRINT_DOCUMENT_CLASS = "mz-print-doc";

/**
 * The print button of every printed page. While the page is shown it puts the print scope on <html> and the one @page rule in <head>
 * through usePrintScope, so Ctrl+P prints the same; both are removed when the page is hidden (Next keeps a visited page mounted but
 * hidden) or unmounted, so nothing leaks into the next page's printout (I4-1).
 *  - scope "report" (default): the page itself prints (a report, a statement, a share page), the shell hidden;
 *  - scope "document": only the page's PrintDocument prints (an in-app document whose screen is not paper).
 * `pageCss` is the older form (a raw @page body), kept for the pages that still pass one; `paper` names the sheet.
 * Before printing it waits for the logo and the fonts, so the first printout is never without them.
 */
export function PrintAction({ label, paper = "a4-landscape", scope = "report", pageCss }: {
  label: string; paper?: Paper; scope?: "report" | "document"; pageCss?: string;
}) {
  const page = pageCss ?? PAPER_CSS[paper];
  usePrintScope(scope === "document" ? PRINT_DOCUMENT_CLASS : PRINT_REPORT_CLASS, page, { pageNumbers: true });
  return <Button onClick={() => void printWhenReady()}>{label}</Button>;
}

async function printWhenReady() {
  const images = Array.from(document.querySelectorAll<HTMLImageElement>(".mz-pd__logo"));
  const ready = Promise.all([...images.map((i) => (i.complete ? undefined : i.decode().catch(() => undefined))), document.fonts?.ready]);
  // a logo that never loads does not hold the print back
  await Promise.race([ready, new Promise((r) => setTimeout(r, 3000))]);
  window.print();
}
