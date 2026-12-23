import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { WithReturn } from "@/components/ReturnBanner";
import { Alert } from "@/components/ui/Alert";
import { SavedBefore } from "@/components/ui/SavedBefore";
import { Button } from "@/components/ui/Button";
import { Actions, Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { EmployeeForm } from "@/features/hr/components/EmployeeForm";
import { IdentityPanelLazy } from "@/features/hr/components/IdentityPanelLazy";
import { PayPanelLazy } from "@/features/hr/components/PayPanelLazy";
import { hrService } from "@/features/hr/service";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { hrShell } from "../../hr-ctx";
import { employeeFormData } from "../employee-data";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function EmployeePage({ params, searchParams }: PageProps<"/[companyId]/hr/employees/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Employee params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/**
 * An employee's card: his details (hr.employees.manage changes them; a fix link «أضف الهاتف» for the payslip lands here, and goes back),
 * the identity (hr.employees.manage only, M4: the panel is rendered and its row read for no one else), his pay (hr.payroll.view only,
 * q9) and the way to give him an advance (hr.advances.manage).
 */
async function Employee({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => !!(c.hrView || c.hrEmployees), "employees");
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const [t, employee] = await Promise.all([getTranslations("hr.employee"), hrService.employee(companyId, id)]);
  if (!employee) notFound();
  const c = shell.can;
  const [data, pay, identity, contact] = await Promise.all([
    employeeFormData(companyId, shell, { departmentId: employee.departmentId, memberId: employee.memberId }),
    c.hrPayrollView ? Promise.all([hrService.salaries(companyId, id), hrService.employeeComponents(companyId, id), hrService.payComponents(companyId)]) : null,
    c.hrEmployees ? hrService.identity(companyId, id) : undefined,
    // T009: the owner, HR and the accountants read them; a branch manager does not (RLS answers him with nothing)
    c.hrView || c.hrEmployees || c.hrPayrollView ? hrService.contact(companyId, id) : null,
  ]);
  // the bank account is shown to hr.employees.manage only (carry 3; the column's own privacy is a follow-up)
  const shown = c.hrEmployees ? employee : { ...employee, bankAccount: null };
  const back = safeReturnPath(sp[RETURN_PARAM], companyId);
  return (
    <WithReturn companyId={companyId} sp={sp}>
      <Stack gap="lg">
        <PageHeader title={<bdi>{employee.fullName}</bdi>} intro={<bdi dir="ltr">{employee.code}</bdi>} actions={c.hrAdvances && employee.status === "active" ? (
          <Actions><Button icon="wallet" href={hrefWithBranch(`/${companyId}/hr/advances/new?employee=${id}`, currentBranchId(sp, shell.branches))}>{t("giveAdvance")}</Button></Actions>
        ) : undefined} />
        {sp.saved === "1" ? <Alert tone="success">{t("saved")}</Alert> : null}
        {sp.saved === "again" ? <SavedBefore /> : null}
        <EmployeeForm companyId={companyId} employee={shown} {...data} canManage={!!c.hrEmployees} back={back} contact={contact} />
        {identity !== undefined ? (
          <IdentityPanelLazy companyId={companyId} employeeId={id} identity={identity} hiredOn={employee.hiredOn} today={data.today} />
        ) : null}
        {pay ? (
          <PayPanelLazy companyId={companyId} employeeId={id} salaries={pay[0]} components={pay[1]} catalog={pay[2]} canWrite={!!c.hrEmployees}
            hiredOn={employee.hiredOn} today={data.today} />
        ) : null}
      </Stack>
    </WithReturn>
  );
}
