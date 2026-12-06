import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { CashAccountsManager } from "@/features/accounting/components/CashAccountsManager";
import { accountingService } from "@/features/accounting/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function CashPage({ params }: PageProps<"/[companyId]/accounting/cash">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Cash params={params} />
    </Suspense>
  );
}

async function Cash({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.accounts && !shell?.can.vouchers) return <NoPermission />;
  const [t, boxes] = await Promise.all([getTranslations("accounting"), accountingService.listCashAccounts(companyId)]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("cash.title")}</h1>
      </div>
      <CashAccountsManager companyId={companyId} boxes={boxes} branches={shell.branches} canManage={shell.can.accounts} />
    </div>
  );
}
