import { todayIso } from "@/lib/date/dates";
import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { AdvanceForm } from "@/features/hr/components/AdvanceForm";
import { hrService } from "@/features/hr/service";
import { salesService } from "@/features/sales/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { byDocumentBranch, documentPlace } from "@/lib/branch/document-default";
import { hrShell } from "../../hr-ctx";

export default function NewAdvancePage({ params, searchParams }: PageProps<"/[companyId]/hr/advances/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewAdvance params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «اصرف سلفة» (hr.advances.manage at the employee's and the box's branch). Pound boxes only (q4: deducted from a pound salary). */
async function NewAdvance({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => !!c.hrAdvances, "advances");
  if (refusal || !shell) return refusal;
  const [t, employees, boxes, zone] = await Promise.all([
    getTranslations("hr.advance"), hrService.employees(companyId, { status: "active" }), salesService.cashBoxes(companyId), hrService.companyZone(companyId),
  ]);
  const inScope = (branchId: string) => shell.allBranches || shell.branches.some((b) => b.id === branchId);
  const month = todayIso(zone).slice(0, 7);
  const current = currentBranchId(sp, shell.branches);
  const place = documentPlace(shell.branches, current, await getLocale());
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} />
      {/* T7-F fix 1: keyed on ?employee=: another employee's «اصرف سلفة» on the kept-alive page opens on that employee */}
      <AdvanceForm key={typeof sp.employee === "string" ? sp.employee : ""} companyId={companyId} month={month} initialEmployee={typeof sp.employee === "string" ? sp.employee : undefined}
        employees={employees.map((e) => ({ value: e.id, label: `${e.fullName} (${e.code})` }))}
        boxes={byDocumentBranch(boxes.filter((b) => b.currency === "SDG" && inScope(b.branchId)).map((b) => ({ value: b.id, label: b.name, branchId: b.branchId })),
          (b) => b.branchId, shell.branches, current)} place={place} />
    </Stack>
  );
}
