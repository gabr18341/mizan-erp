import { ReportPreview } from "../ReportPreview";
import { sampleInterbranch } from "../accounting-sample";
import { sampleShell } from "../sample";

/** «مطابقة الفروع» narrowed to one branch: the total is the neutral «مجموع الفروع الظاهرة», never «يجب أن يكون صفراً». */
export default function InterbranchPartialPreview() {
  const main = sampleShell.branches[0].id;
  const data = {
    ...sampleInterbranch,
    rows: sampleInterbranch.rows.filter((r) => r.branch_id === main),
    pairs: [],
    totals: { company_balance: 850_000 },
    warnings: [],
  };
  return <ReportPreview kind="interbranch" data={data} filters={{ asOf: "2026-11-30", branchIds: [main] }} />;
}
