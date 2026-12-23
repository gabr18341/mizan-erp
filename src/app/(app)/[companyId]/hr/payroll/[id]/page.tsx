import { getLocale, getTranslations } from "next-intl/server";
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
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { byDocumentBranch, documentPlace } from "@/lib/branch/document-default";
import { hrShell } from "../../hr-ctx";
import { companyLetterhead } from "../../../print-letterhead";

export default function RunPage({ params, searchParams }: PageProps<"/[companyId]/hr/payroll/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Run params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** One payroll run: its facts (a correction names the run it corrects), its lines and the steps its state allows. */
async function Run({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await hrShell(companyId, (c) => !!c.hrPayrollView, "payroll");
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const [t, tp, run, boxes] = await Promise.all([getTranslations("hr.payroll"), getTranslations("printDoc"), hrService.run(companyId, id),
    salesService.cashBoxes(companyId)]);
  if (!run) notFound();
  const letterhead = await companyLetterhead(companyId, { seller: run.sellerSnapshot });
  const names = new Map(shell.branches.map((b) => [b.id, b.nameAr]));
  const inScope = (branchId: string) => shell.allBranches || shell.branches.some((b) => b.id === branchId);
  // a run of every branch, opened by a member of some: his lines are of these branches alone, on the screen and on paper
  const only = run.branchId || shell.allBranches ? null : shell.branches.map((b) => b.nameAr).join("، ");
  const open = run.corrections.find((x) => x.status === "draft") ?? null;
  const tone = run.status === "draft" ? "draft" : run.status === "cancelled" ? "cancelled" : "posted";
  const branchNames = Object.fromEntries(names);
  const current = run.branchId ?? currentBranchId(sp, shell.branches);
  const place = documentPlace(shell.branches, current, await getLocale(), currentBranchId(sp, shell.branches));
  return (
    <Stack gap="lg">
      <NoPrint>
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={<bdi dir="ltr">{run.number}</bdi>} intro={<StatusBadge tone={tone}>{t(`status.${run.status}`)}</StatusBadge>}
        actions={<PrintAction label={tp("print")} paper="a4-landscape" scope="document" running={run.status === "draft" || run.status === "cancelled" ? `${t(`status.${run.status}`)} · ${run.number}` : run.number} />} />
      <DescriptionList items={[
        { term: t("month"), value: <bdi dir="ltr">{run.month.slice(0, 7)}</bdi> },
        { term: t("branch"), value: run.branchId ? <bdi>{names.get(run.branchId) ?? "—"}</bdi> : only !== null ? <bdi data-testid="run-branches">{only}</bdi> : t("allBranches") },
        { term: t("kind"), value: t(`kindName.${run.kind}`) },
        ...(run.correctsRunId ? [{ term: t("corrects"), value: <Link href={hrefWithBranch(`/${companyId}/hr/payroll/${run.correctsRunId}`, currentBranchId(sp, shell.branches))}><bdi dir="ltr">{run.correctsRunNumber ?? "—"}</bdi></Link> }] : []),
        ...(run.reason ? [{ term: t("reason"), value: <bdi>{run.reason}</bdi> }] : []),
        ...(run.cancelReason ? [{ term: t("cancelReason"), value: <bdi>{run.cancelReason}</bdi> }] : []),
      ]} />
      {/* R42: the pay starts on a box of the run's own branch; an all-branches run on the shell's branch, else the main one */}
      <RunView companyId={companyId} run={run} branchNames={branchNames} openCorrection={open}
        boxes={byDocumentBranch(boxes.filter((b) => b.currency === "SDG" && inScope(b.branchId)).map((b) => ({ value: b.id, label: b.name, branchId: b.branchId })),
          (b) => b.branchId, shell.branches, current)} place={place}
        can={{ prepare: !!shell.can.hrPayrollPrepare, post: !!shell.can.hrPayrollPost }} />
    </Stack>
      </NoPrint>
      <RunPrint run={run} branchNames={branchNames} letterhead={letterhead} only={only} />
    </Stack>
  );
}
