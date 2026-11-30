import { ReportPreview } from "../ReportPreview";
import { sampleBalanceSheet } from "../accounting-sample";

/** Balance sheet as of 30/11/2026 (3213 computed from the year's result). */
export default function BalanceSheetPreview() {
  return <ReportPreview kind="balance-sheet" data={sampleBalanceSheet} filters={{ asOf: "2026-11-30" }} />;
}
