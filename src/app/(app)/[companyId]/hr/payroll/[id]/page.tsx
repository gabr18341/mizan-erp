import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPrint, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { DescriptionList } from "@/components/ui/List";
import { PrintAction } from "@/components/ui/PrintAction";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { PageHeader } from "@/components/ui/text";
import { RunPrint } from "@/features/hr/components/RunPrint";
import { RunView } from "@/features/hr/components/RunView";
import { hrService } from "@/features/hr/service";
import { salesService } from "@/features/sales/service";
import { hrShell } from "../../hr-ctx";
import { companyLetterhead } from "../../../print-letterhead";

export default function RunPage({ params }: PageProps<"/[companyId]/hr/payroll/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Run params={params} />
    </Suspense>
  );
}

/** One payroll run: its facts (a correction names the run it corrects), its lines and the steps its state allows. */
async function Run({ params }: { params: Promise<{ companyId: string; id: string }> }) {
  const { companyId, id } = await params;
  const { shell, refusal } = await hrShell(companyId, (c) => !!c.hrPayrollView, "payroll");
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const [t, tp, run, boxes, letterhead] = await Promise.all([getTranslations("hr.payroll"), getTranslations("printDoc"), hrService.run(companyId, id),
    salesService.cashBoxes(companyId), companyLetterhead(companyId)]);
  if (!run) notFound();
  const names = new Map(shell.branches.map((b) => [b.id, b.nameAr]));
  const inScope = (branchId: string) => shell.allBranches || shell.branches.some((b) => b.id === branchId);
  const open = run.corrections.find((x) => x.status === "draft") ?? null;
  const tone = run.status === "draft" ? "draft" : run.status === "cancelled" ? "cancelled" : "posted";
  const branchNames = Object.fromEntries(names);
  return (
    <Stack gap="lg">
      <NoPrint>
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={<bdi dir="ltr">{run.number}</bdi>} intro={<StatusBadge tone={tone}>{t(`status.${run.status}`)}</StatusBadge>}
        actions={<PrintAction label={tp("print")} paper="a4-landscape" scope="document" />} />
      <DescriptionList items={[
        { term: t("month"), value: <bdi dir="ltr">{run.month.slice(0, 7)}</bdi> },
        { term: t("branch"), value: run.branchId ? <bdi>{names.get(run.branchId) ?? "—"}</bdi> : t("allBranches") },
        { term: t("kind"), value: t(`kindName.${run.kind}`) },
        ...(run.correctsRunId ? [{ term: t("corrects"), value: <Link href={`/${companyId}/hr/payroll/${run.correctsRunId}`}><bdi dir="ltr">{run.correctsRunNumber ?? "—"}</bdi></Link> }] : []),
        ...(run.reason ? [{ term: t("reason"), value: <bdi>{run.reason}</bdi> }] : []),
        ...(run.cancelReason ? [{ term: t("cancelReason"), value: <bdi>{run.cancelReason}</bdi> }] : []),
      ]} />
      <RunView companyId={companyId} run={run} branchNames={branchNames} openCorrection={open}
        boxes={boxes.filter((b) => b.currency === "SDG" && inScope(b.branchId)).map((b) => ({ value: b.id, label: b.name }))}
        can={{ prepare: !!shell.can.hrPayrollPrepare, post: !!shell.can.hrPayrollPost }} />
    </Stack>
      </NoPrint>
      <RunPrint run={run} branchNames={branchNames} letterhead={letterhead} />
    </Stack>
  );
}
