import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { ReturnBanner } from "@/components/ReturnBanner";
import { Button } from "@/components/ui/Button";
import { Pagination } from "@/components/ui/Pagination";
import { Tabs } from "@/components/ui/Tabs";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PageHeader, Text } from "@/components/ui/text";
import { DocumentSearch } from "@/features/sales/components/DocumentSearch";
import { QuoteList } from "@/features/sales/components/QuoteList";
import { salesService } from "@/features/sales/service";
import { BRANCH_PARAM, currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import type { QuoteStatus } from "@/types/sales";
import { getShell } from "../../shell-data";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

const TABS: QuoteStatus[] = ["draft", "sent", "accepted", "rejected", "converted"];

export default function QuotesPage({ params, searchParams }: PageProps<"/[companyId]/sales/quotes">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Quotes params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «عروض الأسعار»: the quotes by status (RLS: the member's branches; the shell's current branch narrows it), 100 a page, older ones after. */
async function Quotes({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, te, shell] = await Promise.all([getTranslations("sales"), getTranslations("exports"), getShell(companyId)]);
  if (!shell?.can.salesCreate && !shell?.can.salesPost) return <NoPermission />;
  const status = TABS.find((s) => s === sp.status);
  const q = typeof sp.q === "string" ? sp.q.trim().slice(0, 60) : "";
  const before = typeof sp.before === "string" && !q ? sp.before : null; // a search answers its first hundred, without pages, and says when there are more
  const branchId = currentBranchId(sp, shell.branches);
  const found = await salesService.quotes(companyId, { status, branchId, before, ...(q ? { q } : {}) });
  const rows = found.slice(0, 100);
  const base = `/${companyId}/sales/quotes`;
  const scope = branchScope(shell, sp, base);
  const tab = (s?: QuoteStatus) => hrefWithBranch(s ? `${base}?status=${s}` : base, branchId);
  const last = rows.length === 100 && !q ? rows[rows.length - 1] : null;
  const next = last ? hrefWithBranch(`${base}?${new URLSearchParams({ ...(status ? { status } : {}), before: `${last.date}|${last.number}` })}`, branchId) : null;
  const canCreate = shell.can.salesCreate;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("quotes.title")}
        actions={(
          <Actions>
            {canCreate ? <Button variant="primary" icon="plus" href={hrefWithBranch(`${base}/new`, branchId)}>{t("quotes.new")}</Button> : null}
            {/* the Excel (CSV) of this list: the same status, search and branch, every page of it */}
            {rows.length > 0 ? <NoPrint><DownloadLink variant="button" href={hrefWithBranch(`/api/sales/export/quotes?${new URLSearchParams({ company: companyId, ...(status ? { status } : {}), ...(q ? { q } : {}) })}`, branchId)}>{te("download")}</DownloadLink></NoPrint> : null}
          </Actions>
        )} />
      <ReturnBanner companyId={companyId} searchParams={sp} />
      <BranchNote scope={scope} />
      <Tabs label={t("quotes.tabsLabel")} active={status ?? "all"}
        items={[{ id: "all", label: t("quotes.all"), href: tab() }, ...TABS.map((s) => ({ id: s, label: t(`quotes.status.${s}`), href: tab(s) }))]} />
      {rows.length > 0 || q ? <DocumentSearch action={base} q={q} keep={{ status, [BRANCH_PARAM]: branchId }} /> : null}
      {found.length > 100 ? <Text variant="meta" testId="search-more">{t("docSearch.more", { n: 100 })}</Text> : null}
      <QuoteList searched={q !== ""} companyId={companyId} rows={rows} branch={branchId} scope={scope} canCreate={canCreate} filtered={!!status} />
      {before || next ? (
        <Pagination label={t("quotes.pages")} firstHref={before ? tab(status) : null} nextHref={next} firstLabel={t("quotes.newest")} nextLabel={t("quotes.older")} />
      ) : null}
    </Stack>
  );
}
