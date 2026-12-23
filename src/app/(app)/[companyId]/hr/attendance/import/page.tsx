import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { HrImport } from "@/features/hr/components/HrImport";
import { hrShell } from "../../hr-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function AttendanceImportPage({ params, searchParams }: PageProps<"/[companyId]/hr/attendance/import">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <AttendanceImport params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «استيراد ملف الحضور» (q6: a fingerprint device's file; hr.attendance.manage at each employee's branch). */
async function AttendanceImport({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => !!c.hrAttendance, "attendance");
  if (refusal || !shell) return refusal;
  const t = await getTranslations("hr.import");
  return (
    <Stack gap="lg">
      <PageHeader title={t("title.attendance")} />
      <HrImport companyId={companyId} kind="attendance" listHref={hrefWithBranch(`/${companyId}/hr/attendance`, currentBranchId(sp, shell.branches))} />
    </Stack>
  );
}
