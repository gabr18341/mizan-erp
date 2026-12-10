import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { VouchersManager } from "@/features/accounting/components/VouchersManager";
import { accountingService } from "@/features/accounting/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function VouchersPage({ params }: PageProps<"/[companyId]/accounting/vouchers">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Vouchers params={params} />
    </Suspense>
  );
}

async function Vouchers({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.vouchers) return <NoPermission />;
  const [t, vouchers, boxes, accounts] = await Promise.all([
    getTranslations("accounting"),
    accountingService.listVouchers(companyId),
    accountingService.listCashAccounts(companyId),
    accountingService.listAccounts(companyId),
  ]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("vouchers.title")}</h1>
      </div>
      <VouchersManager companyId={companyId} vouchers={vouchers} boxes={boxes} accounts={accounts} canPost={shell.can.vouchers} />
    </div>
  );
}
