import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { ReturnBanner } from "@/components/ReturnBanner";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Button } from "@/components/ui/Button";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { ReceiptList } from "@/features/sales/components/SalesDocuments";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { salesService } from "@/features/sales/service";
import { canReadReceipts } from "@/lib/nav/sections";
import { getShell } from "../../shell-data";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

/** «سندات القبض» (nav round N4 item 3): the customers' receipts, each opening its document; «تحصيل من عميل» makes one. */
export default function ReceiptsPage({ params, searchParams }: PageProps<"/[companyId]/sales/receipts">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Receipts params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Receipts({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, shell] = await Promise.all([getTranslations("sales"), getShell(companyId)]);
  if (!shell || !canReadReceipts(shell.can)) return <NoPermission />;
  const branch = currentBranchId(sp, shell.branches);
  const scope = branchScope(shell, sp, `/${companyId}/sales/receipts`);
  const rows = await salesService.receipts(companyId, { limit: 200, branchId: branch });
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("receipts.title")} intro={t("receipts.intro")}
        actions={shell.can.receiptPost ? <Button variant="primary" icon="plus" href={hrefWithBranch(`/${companyId}/sales/collect`, branch)}>{t("receipts.new")}</Button> : undefined} />
      <ReturnBanner companyId={companyId} searchParams={searchParams} />
      <BranchNote scope={scope} />
      <ReceiptList companyId={companyId} rows={rows} branch={branch} scope={scope} canCollect={shell.can.receiptPost} />
    </Stack>
  );
}
