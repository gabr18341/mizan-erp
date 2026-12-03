"use client";

import { Button } from "./Button";
import { usePrintScope } from "./use-print-scope";

/** The page rule of a printed report: A4 landscape with a margin (a wide table fits). */
export const REPORT_PAGE_CSS = "size: A4 landscape; margin: 12mm;";
export const PRINT_REPORT_CLASS = "mz-print-report";

/**
 * A print button for a report page. While the page is shown it puts the report print scope on <html> (PRINT_REPORT_CLASS) and the one
 * @page rule in <head> through usePrintScope, so Ctrl+P prints the report too; both are removed when the page is hidden (Next keeps a
 * visited page mounted but hidden) or unmounted, so nothing leaks into the next page's printout (I4-1).
 */
export function PrintAction({ label, pageCss = REPORT_PAGE_CSS }: { label: string; pageCss?: string }) {
  usePrintScope(PRINT_REPORT_CLASS, pageCss);
  return <Button onClick={() => window.print()}>{label}</Button>;
}
