import { ReportPreview } from "../ReportPreview";
import { sampleTrialBalance } from "../accounting-sample";

/** Trial balance «حسب الفرع» with the 3214 (opening balances) warning. */
export default function TrialBalancePreview() {
  return <ReportPreview kind="trial-balance" data={sampleTrialBalance} filters={{ from: "2026-01-01", to: "2026-11-30", byBranch: true }} />;
}
