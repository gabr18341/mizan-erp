import { ReportPreview } from "../ReportPreview";
import { sampleInterbranch } from "../accounting-sample";

/** «مطابقة الفروع»: one matched pair, one off by 50,000 (and the company-level warning). */
export default function InterbranchPreview() {
  return <ReportPreview kind="interbranch" data={sampleInterbranch} filters={{ asOf: "2026-11-30" }} wholeCompany />;
}
