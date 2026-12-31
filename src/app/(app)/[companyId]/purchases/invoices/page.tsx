import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Button } from "@/components/ui/Button";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { Tabs } from "@/components/ui/Tabs";
import { PageHeader } from "@/components/ui/text";
import { InvoicesTable } from "@/features/purchases/components/PurchaseLists";
import { purchasesService } from "@/features/purchases/service";
import { purchaseShell } from "../purchases-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function InvoicesPage({ params, searchParams }: PageProps<"/[companyId]/purchases/invoices">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Invoices params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Invoices({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!(c.purchaseInvoice || c.purchaseOrder));
  if (refusal || !shell) return refusal;
  const [t, te] = await Promise.all([getTranslations("purchases.invoices"), getTranslations("exports")]);
  const tab = sp.tab === "drafts" ? "drafts" : sp.tab === "unreceived" ? "unreceived" : "posted";
  const branch = currentBranchId(sp, shell.branches);
  const rows = await purchasesService.invoices(companyId, { branchId: branch, ...(tab === "drafts" ? { status: "draft" } : {}), ...(tab === "unreceived" ? { unreceived: true } : {}) });
  const base = `/${companyId}/purchases/invoices`;
  const scope = branchScope(shell, sp, base);
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")}
        actions={(
          <Actions>
            {shell.can.purchaseInvoice ? <Button variant="primary" icon="plus" href={hrefWithBranch(`${base}/new`, branch)}>{t("new")}</Button> : null}
            {/* the Excel (CSV) of this list: the same tab and branch */}
            {rows.length > 0 ? <NoPrint><DownloadLink variant="button" href={hrefWithBranch(`/api/purchases/export/invoices?company=${companyId}${tab === "posted" ? "" : `&tab=${tab}`}`, branch)}>{te("download")}</DownloadLink></NoPrint> : null}
          </Actions>
        )} />
      <BranchNote scope={scope} />
      <Tabs label={t("title")} active={tab} items={[{ id: "posted", label: t("posted"), href: hrefWithBranch(base, branch) }, { id: "unreceived", label: t("unreceived"), href: hrefWithBranch(`${base}?tab=unreceived`, branch) }, { id: "drafts", label: t("drafts"), href: hrefWithBranch(`${base}?tab=drafts`, branch) }]} />
      <InvoicesTable companyId={companyId} rows={rows} branch={branch} scope={scope} drafts={tab === "drafts"} unreceived={tab === "unreceived"} />
    </Stack>
  );
}
