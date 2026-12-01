import { ReportPreview } from "../ReportPreview";
import { sampleBranchBalanceSheet } from "../accounting-sample";

/**
 * Balance sheet «حسب الفرع»: the consolidated sheet without 1155 and the INTERBRANCH_NOT_ZERO warning; the main branch
 * keeps its debit 1155 under assets, Khartoum shows its credit 1155 reclassified under current liabilities.
 */
export default function BranchBalanceSheetPreview() {
  return <ReportPreview kind="balance-sheet" data={sampleBranchBalanceSheet} filters={{ asOf: "2026-11-30", byBranch: true }} />;
}
