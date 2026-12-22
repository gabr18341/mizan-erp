import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert } from "@/components/ui/Alert";
import { Card } from "@/components/ui/Card";
import { Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { DescriptionList } from "@/components/ui/List";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { PageHeader } from "@/components/ui/text";
import { day, money } from "@/features/sales/components/format";
import { AdvanceActions } from "@/features/hr/components/AdvanceActions";
import { hrService } from "@/features/hr/service";
import { hrShell } from "../../hr-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function AdvancePage({ params, searchParams }: PageProps<"/[companyId]/hr/advances/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Advance params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** One advance: who, how much, from which box or which correction, and its schedule (postpone / cancel). */
async function Advance({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => !!(c.hrView || c.hrAdvances || c.hrPayrollView), "advances");
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const [t, a] = await Promise.all([getTranslations("hr.advance"), hrService.advance(companyId, id)]);
  if (!a) notFound();
  const c = shell.can;
  const tone = a.status === "active" ? "draft" : a.status === "settled" ? "posted" : "cancelled";
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={<bdi dir="ltr">{a.number}</bdi>} intro={<StatusBadge tone={tone}>{t(`advStatus.${a.status}`)}</StatusBadge>} />
      {sp.done === "1" ? <Alert tone="success"><span data-testid="advance-done">{t("done", { number: a.number })}</span></Alert> : null}
      <Card>
        <DescriptionList items={[
          { term: t("employee"), value: <Link href={hrefWithBranch(`/${companyId}/hr/employees/${a.employeeId}`, currentBranchId(sp, shell.branches))}><bdi>{a.employeeName}</bdi></Link> },
          { term: t("date"), value: <bdi dir="ltr">{day(a.advanceDate)}</bdi> },
          { term: t("amount"), value: <bdi dir="ltr" data-testid="advance-total">{money(a.amount)}</bdi> },
          { term: t("source"), value: a.voucherId ? t("sourceVoucher") : t("sourceCorrection") },
          ...(a.notes ? [{ term: t("notes"), value: <bdi>{a.notes}</bdi> }] : []),
        ]} />
      </Card>
      <AdvanceActions companyId={companyId} advance={a} canPostpone={!!c.hrAdvances}
        canCancel={a.voucherId ? !!c.vouchers : !!c.hrAdvances} />
    </Stack>
  );
}
