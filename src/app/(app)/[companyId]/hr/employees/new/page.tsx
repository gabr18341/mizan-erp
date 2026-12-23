import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { EmployeeForm } from "@/features/hr/components/EmployeeForm";
import { currentBranchId, documentBranchId } from "@/lib/branch/current-branch";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { NO_CONTACT } from "@/types/hr";
import { hrShell } from "../../hr-ctx";
import { employeeFormData } from "../employee-data";

export default function NewEmployeePage({ params, searchParams }: PageProps<"/[companyId]/hr/employees/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewEmployee params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «أضف موظفاً» (hr.employees.manage). His salary is set on his card afterwards (hr.payroll.view). */
async function NewEmployee({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => !!c.hrEmployees, "employees");
  if (refusal || !shell) return refusal;
  const [t, data] = await Promise.all([getTranslations("hr.employee"), employeeFormData(companyId, shell)]);
  return (
    <Stack gap="lg">
      <PageHeader title={t("newTitle")} intro={t("newIntro")} />
      <EmployeeForm companyId={companyId} employee={null} {...data} defaultBranchId={documentBranchId(currentBranchId(sp, shell.branches), shell.branches)} canManage contact={NO_CONTACT} back={safeReturnPath(sp[RETURN_PARAM], companyId)} />
    </Stack>
  );
}
