import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { HrImport } from "@/features/hr/components/HrImport";
import { hrShell } from "../../hr-ctx";

export default function AttendanceImportPage({ params }: PageProps<"/[companyId]/hr/attendance/import">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <AttendanceImport params={params} />
    </Suspense>
  );
}

/** «استيراد ملف الحضور» (q6: a fingerprint device's file; hr.attendance.manage at each employee's branch). */
async function AttendanceImport({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const { shell, refusal } = await hrShell(companyId, (c) => !!c.hrAttendance, "attendance");
  if (refusal || !shell) return refusal;
  const t = await getTranslations("hr.import");
  return (
    <Stack gap="lg">
      <PageHeader title={t("title.attendance")} />
      <HrImport companyId={companyId} kind="attendance" listHref={`/${companyId}/hr/attendance`} />
    </Stack>
  );
}
