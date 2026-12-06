import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { ChartOfAccounts } from "@/features/accounting/components/ChartOfAccounts";
import { accountingService } from "@/features/accounting/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function AccountsPage({ params }: PageProps<"/[companyId]/accounting/accounts">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Accounts params={params} />
    </Suspense>
  );
}

async function Accounts({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.accounts && !shell?.can.journal && !shell?.can.reports) return <NoPermission />;
  const [t, accounts] = await Promise.all([getTranslations("accounting"), accountingService.listAccounts(companyId)]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("accounts.title")}</h1>
      </div>
      <ChartOfAccounts companyId={companyId} accounts={accounts} canManage={shell.can.accounts} />
    </div>
  );
}
