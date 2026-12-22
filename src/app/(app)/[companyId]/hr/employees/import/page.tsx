import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { HrImport } from "@/features/hr/components/HrImport";
import { hrShell } from "../../hr-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function EmployeesImportPage({ params, searchParams }: PageProps<"/[companyId]/hr/employees/import">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <EmployeesImport params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «استيراد الموظفين» (PRD 01 §10, H18): hr.employees.manage; a salary column needs hr.payroll.view too (the server says so). */
async function EmployeesImport({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => !!c.hrEmployees, "employees");
  if (refusal || !shell) return refusal;
  const t = await getTranslations("hr.import");
  return (
    <Stack gap="lg">
      <PageHeader title={t("title.employees")} />
      <HrImport companyId={companyId} kind="employees" listHref={hrefWithBranch(`/${companyId}/hr/employees`, currentBranchId(sp, shell.branches))} />
    </Stack>
  );
}
