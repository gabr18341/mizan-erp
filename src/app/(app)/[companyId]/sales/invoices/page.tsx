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
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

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
  const [rows, me] = await Promise.all([salesService.invoices(companyId, { limit: 200, ...(drafts ? { status: "draft" } : {}) }), salesService.currentUserId()]);
  const base = `/${companyId}/sales/invoices`;
  // the sale form saves AND posts (E4-I4): the same rule as its menu entry
  const canSell = shell.can.salesCreate && shell.can.salesPost;
  return (
    <Stack gap="lg">
      {/* D5 (nav N3): the list's primary action, for a member whose sale form can post */}
      <PageHeader eyebrow={t("eyebrow")} title={t("invoices.title")}
        actions={canSell ? <Button variant="primary" icon="plus" href={hrefWithBranch(`/${companyId}/sales/new`, currentBranchId(sp, shell.branches))}>{t("invoices.new")}</Button> : undefined} />
      {/* opened from «قائمة المسودات» on the sale form (review N3 I-3): the way back */}
      <ReturnBanner companyId={companyId} searchParams={sp} />
      {shell.can.salesCreate ? (
        <Tabs label={t("invoices.tabsLabel")} active={drafts ? "drafts" : "posted"}
          items={[{ id: "posted", label: t("invoices.posted"), href: hrefWithBranch(base, currentBranchId(sp, shell.branches)) }, { id: "drafts", label: t("invoices.drafts"), href: hrefWithBranch(`${base}?tab=drafts`, currentBranchId(sp, shell.branches)) }]} />
      ) : null}
      <InvoiceList companyId={companyId} rows={rows} branch={currentBranchId(sp, shell.branches)} canSell={canSell}
        drafts={drafts ? { canContinue: shell.can.salesCreate && shell.can.salesPost, canCancel: shell.can.salesCancel, me } : undefined} />
    </Stack>
  );
}
