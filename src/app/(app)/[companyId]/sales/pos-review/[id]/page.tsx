import { getLocale, getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { IssueView } from "@/features/pos-review/components/IssueView";
import { heldPermissions } from "@/features/pos-review/components/review-messages";
import { posReviewService } from "@/features/pos-review/service";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { closePermissions, issueActions } from "@/lib/pos/sync-issues";
import { getShell } from "../../../shell-data";

export default function PosIssuePage({ params, searchParams }: PageProps<"/[companyId]/sales/pos-review/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Issue params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** One POS sync issue and the decision on it (fix wave 6). RLS shows it only with pos.sync.resolve at its branch; otherwise 404. */
async function Issue({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.posSyncResolve) return <NoPermission />;
  if (!z.uuid().safeParse(id).success) notFound();
  const [found, people, locale, roles] = await Promise.all([posReviewService.detail(companyId, id), posReviewService.people(companyId), getLocale(), getTranslations("roles")]);
  if (!found) notFound();
  const { issue, names } = found;
  const held = heldPermissions(shell.can);
  const allowed = issueActions(issue, held);
  // a review this member may not close: who may, at its branch (a hint from the roles)
  const holders = issue.status === "open" && issue.kind === "review" && !allowed.close
    ? (await posReviewService.holders(companyId, issue.branchId, closePermissions(issue.codes))).map((h) => h.email ?? (roles.has(h.role) ? roles(h.role) : h.role))
    : null;
  const retryRefs = allowed.edit ? await posReviewService.retryRefs(companyId, issue.branchId) : null;
  const branch = shell.branches.find((b) => b.id === issue.branchId);
  const branchName = branch ? (locale === "en" && branch.nameEn ? branch.nameEn : branch.nameAr) : "—";
  const tab = issue.status !== "open" ? "?tab=done" : issue.kind === "review" ? "?tab=review" : "";
  const boardHref = hrefWithBranch(`/${companyId}/sales/pos-review${tab}`, currentBranchId(sp, shell.branches));
  return <IssueView branch={currentBranchId(sp, shell.branches)} companyId={companyId} issue={issue} names={names} people={people} branchName={branchName} allowed={allowed}
    holders={holders} retryRefs={retryRefs} boardHref={boardHref}
    canOpenInvoice={shell.can.salesCreate || shell.can.salesPost || shell.can.customersView} canViewCost={shell.can.costView} />;
}
