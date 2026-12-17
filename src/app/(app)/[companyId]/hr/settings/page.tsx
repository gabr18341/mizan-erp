import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { WithReturn } from "@/components/ReturnBanner";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { HrSettingsForm } from "@/features/hr/components/HrSettingsForm";
import { hrService } from "@/features/hr/service";
import { hrShell } from "../hr-ctx";

export default function HrSettingsPage({ params, searchParams }: PageProps<"/[companyId]/hr/settings">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Settings params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/**
 * «إعدادات الموارد البشرية» (carry 1): hr.employees.manage; the values that change pay and the pay components' rates also need
 * hr.payroll.view (they are not read for anyone else). A fix link (a stopped leave type on attendance) lands here and goes back.
 */
async function Settings({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => !!c.hrEmployees, "settings");
  if (refusal || !shell) return refusal;
  const canPay = !!shell.can.hrPayrollView;
  const [t, settings, leaveTypes, departments, components] = await Promise.all([
    getTranslations("hr.settings"), hrService.settings(companyId), hrService.leaveTypes(companyId), hrService.departments(companyId),
    canPay ? hrService.payComponents(companyId) : null,
  ]);
  return (
    <WithReturn companyId={companyId} sp={sp}>
      <Stack gap="lg">
        <PageHeader title={t("title")} intro={t("intro")} />
        <HrSettingsForm companyId={companyId} settings={settings} leaveTypes={leaveTypes} departments={departments} components={components} canPay={canPay} />
      </Stack>
    </WithReturn>
  );
}
