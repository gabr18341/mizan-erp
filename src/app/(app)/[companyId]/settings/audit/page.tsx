import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { PageState } from "@/components/ui/Alert";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { AuditLog, auditTypes } from "@/features/audit/components/AuditLog";
import { auditFilters, auditHref } from "@/features/audit/model";
import { auditService } from "@/features/audit/service";
import { COMPANY_TZ } from "@/features/inventory/components/stock/stock-format";
import { branchKeep, currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { getShell } from "../../shell-data";

/** «سجل التدقيق» (nav round N4 item 10, N4b): the company's audit log for holders of audit.view (audit_log_list decides). */
export default function AuditPage({ params, searchParams }: PageProps<"/[companyId]/settings/audit">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Audit params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Audit({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, ts, shell] = await Promise.all([getTranslations("settings.audit"), getTranslations("settings"), getShell(companyId)]);
  if (!shell?.can.auditView) return <NoPermission />;
  const { filters, form, invalid, inverted } = auditFilters(sp, COMPANY_TZ);
  const branch = currentBranchId(sp, shell.branches);
  const base = `/${companyId}/settings/audit`;
  // a start after the end reads nothing (the field says it)
  const [page, people] = await Promise.all([
    inverted ? { ok: true as const, operations: [], next: null } : auditService.page(companyId, filters), auditService.people(companyId),
  ]);
  const names = page.ok ? await auditService.names(companyId, page.operations) : null;
  if (!page.ok && page.code === "INSUFFICIENT_PERMISSION") return <NoPermission />;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={ts("eyebrow")} title={t("title")} intro={t("intro")} />
      {page.ok && names ? (
        <AuditLog base={base} keep={branchKeep(branch)} operations={page.operations} names={names} types={auditTypes(shell.can)}
          hrefOf={(path) => hrefWithBranch(`/${companyId}/${path}`, branch)} form={form} invalid={invalid} inverted={inverted} people={people}
          firstHref={filters.cursor ? hrefWithBranch(auditHref(base, form, null), branch) : null} nextHref={page.next ? hrefWithBranch(auditHref(base, form, page.next), branch) : null} />
      ) : <PageState tone="error">{!page.ok && page.code === "VALIDATION_FAILED" ? t("badFilter") : t("failed")}</PageState>}
    </Stack>
  );
}
