"use client";

import { Button } from "./Button";
import { usePrintScope } from "./use-print-scope";

/** The papers of a printed document (unified printing): a document is A4 portrait, a report or statement A4 landscape. */
export type Paper = "a4" | "a4-landscape";
export const PAPER_CSS: Record<Paper, string> = {
  a4: "size: A4 portrait; margin: 14mm 14mm 16mm;",
  "a4-landscape": "size: A4 landscape; margin: 12mm 12mm 14mm;",
};
export const PRINT_REPORT_CLASS = "mz-print-report";
/** A page whose printed document (PrintDocument) prints alone: the page's own screen is not printed. */
export const PRINT_DOCUMENT_CLASS = "mz-print-doc";

/**
 * The print button of every printed page. While the page is shown it puts the print scope on <html> and the one @page rule in <head>
 * through usePrintScope, so Ctrl+P prints the same; both are removed when the page is hidden (Next keeps a visited page mounted but
 * hidden) or unmounted, so nothing leaks into the next page's printout (I4-1).
 *  - scope "report" (default): the page itself prints (a report, a statement, a share page), the shell hidden;
 *  - scope "document": only the page's PrintDocument prints (an in-app document whose screen is not paper).
 * `paper` names the sheet. `running` = what every sheet says beside its page number: the document's number, and its status when it is not in
 * force («ملغاة · INV-7»), so a loose page 3 names its document.
 * Before printing it waits for the logo and the fonts, so the first printout is never without them.
 */
export function PrintAction({ label, paper = "a4-landscape", scope = "report", running }: {
  label: string; paper?: Paper; scope?: "report" | "document"; running?: string;
}) {
  usePrintScope(scope === "document" ? PRINT_DOCUMENT_CLASS : PRINT_REPORT_CLASS, PAPER_CSS[paper], { pageNumbers: true, running });
  return <Button onClick={printWhenReady}>{label}</Button>;
}

function printWhenReady() {
  const waiting = Array.from(document.querySelectorAll<HTMLImageElement>(".mz-pd__logo")).filter((i) => !i.complete);
  // nothing to wait for: print inside the tap itself (Safari on a phone may refuse a print that comes later)
  if (waiting.length === 0 && document.fonts?.status !== "loading") return window.print();
  const ready = Promise.all([...waiting.map((i) => i.decode().catch(() => undefined)), document.fonts?.ready]);
  // a logo that never loads does not hold the print back
  void Promise.race([ready, new Promise((r) => setTimeout(r, 3000))]).then(() => window.print());
}
