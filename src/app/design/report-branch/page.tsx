import { Suspense } from "react";
import { filtersFromSearch } from "@/features/accounting/schemas";
import { ReportPreview } from "../ReportPreview";
import { sampleTrialBalance } from "../accounting-sample";

/** Trial balance whose filters come from the URL like the real report page (R44: the branch filter follows ?branch=). */
export default function ReportBranchPreview({ searchParams }: PageProps<"/design/report-branch">) {
  return (
    <Suspense fallback={null}>
      <Body searchParams={searchParams} />
    </Suspense>
  );
}

async function Body({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const filters = filtersFromSearch(await searchParams);
  return <ReportPreview kind="trial-balance" data={sampleTrialBalance} filters={{ from: "2026-01-01", to: "2026-11-30", ...filters }} />;
}
