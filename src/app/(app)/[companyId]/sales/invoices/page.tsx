import { getTranslations } from "next-intl/server";
import { ReturnBanner } from "@/components/ReturnBanner";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Button } from "@/components/ui/Button";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PageHeader, Text } from "@/components/ui/text";
import { Tabs } from "@/components/ui/Tabs";
import { DocumentSearch } from "@/features/sales/components/DocumentSearch";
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
  const [t, te, shell] = await Promise.all([getTranslations("sales"), getTranslations("exports"), getShell(companyId)]);
  if (!shell?.can.salesCreate && !shell?.can.salesPost) return <NoPermission />;
  // «مسودات» (review I-2): drafts a refused or abandoned sale left are listed (RLS: the member's branches), to continue or cancel
  const drafts = shell.can.salesCreate && sp.tab === "drafts";
  // T012: the invoices with goods still to deliver
  const undelivered = sp.tab === "undelivered";
  const tab = drafts ? "drafts" : undelivered ? "undelivered" : null;
  const branch = currentBranchId(sp, shell.branches);
  const q = typeof sp.q === "string" ? sp.q.trim().slice(0, 60) : "";
  const [found, me] = await Promise.all([salesService.invoices(companyId, { limit: q ? 201 : 200, branchId: branch, ...(q ? { q } : {}), ...(drafts ? { status: "draft" } : {}), ...(undelivered ? { undelivered } : {}) }), salesService.currentUserId()]);
  const rows = found.slice(0, 200);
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
        actions={(
          <Actions>
            {canSell ? <Button variant="primary" icon="plus" href={hrefWithBranch(`/${companyId}/sales/new`, branch)}>{t("invoices.new")}</Button> : null}
            {/* the Excel (CSV) of this list: the same tab, search and branch */}
            {rows.length > 0 ? <NoPrint><DownloadLink variant="button" href={hrefWithBranch(`/api/sales/export/invoices?${new URLSearchParams({ company: companyId, ...(tab ? { tab } : {}), ...(q ? { q } : {}) })}`, branch)}>{te("download")}</DownloadLink></NoPrint> : null}
          </Actions>
        )} />
      {/* opened from «قائمة المسودات» on the sale form (review N3 I-3): the way back */}
      <ReturnBanner companyId={companyId} searchParams={sp} />
      <BranchNote scope={scope} landed={at} />
      <Tabs label={t("invoices.tabsLabel")} active={tab ?? "posted"} items={[
        { id: "posted", label: t("invoices.posted"), href: hrefWithBranch(base, branch) },
        { id: "undelivered", label: t("invoices.undelivered"), href: hrefWithBranch(`${base}?tab=undelivered`, branch) },
        ...(shell.can.salesCreate ? [{ id: "drafts", label: t("invoices.drafts"), href: hrefWithBranch(`${base}?tab=drafts`, branch) }] : []),
      ]} />
      {rows.length > 0 || q ? <DocumentSearch action={base} q={q} keep={{ tab, [BRANCH_PARAM]: branch }} /> : null}
      {found.length > 200 ? <Text variant="meta" testId="search-more">{t("docSearch.more", { n: 200 })}</Text> : null}
      <InvoiceList undelivered={undelivered} searched={q !== ""} companyId={companyId} rows={rows} branch={branch} scope={scope} canSell={canSell}
        drafts={drafts ? { canContinue: shell.can.salesCreate && shell.can.salesPost, canCancel: shell.can.salesCancel, me } : undefined} />
    </Stack>
  );
}
