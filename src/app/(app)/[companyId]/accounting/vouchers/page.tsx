import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { VouchersManager } from "@/features/accounting/components/VouchersManager";
import { accountingService } from "@/features/accounting/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { byDocumentBranch, documentPlace } from "@/lib/branch/document-default";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function VouchersPage({ params, searchParams }: PageProps<"/[companyId]/accounting/vouchers">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Vouchers params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Vouchers({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.vouchers) return <NoPermission />;
  const [t, vouchers, boxes, accounts] = await Promise.all([
    getTranslations("accounting"),
    accountingService.listVouchers(companyId),
    accountingService.listCashAccounts(companyId),
    accountingService.listAccounts(companyId),
  ]);
  const current = currentBranchId(sp, shell.branches);
  const place = documentPlace(shell.branches, current, await getLocale());
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("vouchers.title")}</h1>
      </div>
      <VouchersManager companyId={companyId} vouchers={vouchers} boxes={byDocumentBranch(boxes, (b) => b.branchId, shell.branches, current)} place={place} accounts={accounts} canPost={shell.can.vouchers} />
    </div>
  );
}
