import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { Tabs } from "@/components/ui/Tabs";
import { PageHeader } from "@/components/ui/text";
import { InvoicesTable } from "@/features/purchases/components/PurchaseLists";
import { purchasesService } from "@/features/purchases/service";
import { purchaseShell } from "../purchases-ctx";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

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
  const t = await getTranslations("purchases.invoices");
  const tab = sp.tab === "drafts" ? "drafts" : "posted";
  const rows = await purchasesService.invoices(companyId, tab === "drafts" ? { status: "draft" } : {});
  const base = `/${companyId}/purchases/invoices`;
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")}
        actions={shell.can.purchaseInvoice ? <Button variant="primary" icon="plus" href={hrefWithBranch(`${base}/new`, currentBranchId(sp, shell.branches))}>{t("new")}</Button> : undefined} />
      <Tabs label={t("title")} active={tab} items={[{ id: "posted", label: t("posted"), href: hrefWithBranch(base, currentBranchId(sp, shell.branches)) }, { id: "drafts", label: t("drafts"), href: hrefWithBranch(`${base}?tab=drafts`, currentBranchId(sp, shell.branches)) }]} />
      <InvoicesTable companyId={companyId} rows={rows} branch={currentBranchId(sp, shell.branches)} drafts={tab === "drafts"} />
    </Stack>
  );
}
