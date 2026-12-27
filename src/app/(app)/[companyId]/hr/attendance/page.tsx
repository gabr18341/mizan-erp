import { todayIso } from "@/lib/date/dates";
import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { AttendanceToday } from "@/features/hr/components/AttendanceToday";
import { hrService } from "@/features/hr/service";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { filterDate } from "@/lib/inventory/reports";
import { hrShell } from "../hr-ctx";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function AttendancePage({ params, searchParams }: PageProps<"/[companyId]/hr/attendance">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Attendance params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/**
 * «حضور اليوم» (q6): the active employees of the member's branches (RLS; the current branch when one is chosen), hired by the day and
 * not ended before it, with the day's stored exceptions. A past day may be corrected (?day=); a future day is not offered.
 */
async function Attendance({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => !!c.hrAttendance, "attendance");
  if (refusal || !shell) return refusal;
  const zone = await hrService.companyZone(companyId);
  const today = todayIso(zone);
  const asked = filterDate(typeof sp.day === "string" ? sp.day : undefined);
  const day = asked && asked <= today ? asked : today;
  const branch = currentBranchId(sp, shell.branches);
  const [t, employees, stored, leaveTypes] = await Promise.all([
    getTranslations("hr.attendance"), hrService.employees(companyId, { status: "all", branchId: branch ?? undefined }), hrService.attendanceDay(companyId, day),
    hrService.leaveTypes(companyId),
  ]);
  const people = employees.filter((e) => e.hiredOn <= day && (e.endedOn === null || e.endedOn >= day))
    .map((e) => ({ id: e.id, code: e.code, name: e.fullName }));
  const scope = branchScope(shell, sp, `/${companyId}/hr/attendance`);
  const ids = new Set(people.map((p) => p.id));
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} />
      <BranchNote scope={scope} />
      <AttendanceToday empty={scope ? <BranchEmpty scope={scope}>{null}</BranchEmpty> : undefined} key={day} companyId={companyId} day={day} today={today} people={people} stored={stored.filter((s) => ids.has(s.employeeId))}
        leaveTypes={leaveTypes} importHref={hrefWithBranch(`/${companyId}/hr/attendance/import`, branch)}
        reportHref={hrefWithBranch(`/${companyId}/hr/reports?tab=attendance`, branch)} />
    </Stack>
  );
}
