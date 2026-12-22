import { getTranslations } from "next-intl/server";
import { ReturnBanner } from "@/components/ReturnBanner";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { Tabs } from "@/components/ui/Tabs";
import { InvoiceList } from "@/features/sales/components/InvoiceList";
import { salesService } from "@/features/sales/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { AT_PARAM, BRANCH_PARAM, currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function InvoicesPage({ params, searchParams }: PageProps<"/[companyId]/sales/invoices">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Invoices params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Invoices({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  if (!shell?.can.salesCreate && !shell?.can.salesPost) return <NoPermission />;
  // «مسودات» (review I-2): drafts a refused or abandoned sale left are listed (RLS: the member's branches), to continue or cancel
  const drafts = shell.can.salesCreate && sp.tab === "drafts";
  const branch = currentBranchId(sp, shell.branches);
  const [rows, me] = await Promise.all([salesService.invoices(companyId, { limit: 200, branchId: branch, ...(drafts ? { status: "draft" } : {}) }), salesService.currentUserId()]);
  const base = `/${companyId}/sales/invoices`;
  const scope = branchScope(shell, sp, base);
  // the draft of a quote of another branch (afterConvertHref's `at`): the page says where it is, or the list hides it without a word
  const at = scope ? shell.branches.find((b) => b.id === currentBranchId({ [BRANCH_PARAM]: sp[AT_PARAM] }, shell.branches) && b.id !== branch) : undefined;
  // the sale form saves AND posts (E4-I4): the same rule as its menu entry
  const canSell = shell.can.salesCreate && shell.can.salesPost;
  return (
    <Stack gap="lg">
      {/* D5 (nav N3): the list's primary action, for a member whose sale form can post */}
      <PageHeader eyebrow={t("eyebrow")} title={t("invoices.title")}
        actions={canSell ? <Button variant="primary" icon="plus" href={hrefWithBranch(`/${companyId}/sales/new`, branch)}>{t("invoices.new")}</Button> : undefined} />
      {/* opened from «قائمة المسودات» on the sale form (review N3 I-3): the way back */}
      <ReturnBanner companyId={companyId} searchParams={sp} />
      <BranchNote scope={scope} landed={at} />
      {shell.can.salesCreate ? (
        <Tabs label={t("invoices.tabsLabel")} active={drafts ? "drafts" : "posted"}
          items={[{ id: "posted", label: t("invoices.posted"), href: hrefWithBranch(base, branch) }, { id: "drafts", label: t("invoices.drafts"), href: hrefWithBranch(`${base}?tab=drafts`, branch) }]} />
      ) : null}
      <InvoiceList companyId={companyId} rows={rows} branch={branch} scope={scope} canSell={canSell}
        drafts={drafts ? { canContinue: shell.can.salesCreate && shell.can.salesPost, canCancel: shell.can.salesCancel, me } : undefined} />
    </Stack>
  );
}
