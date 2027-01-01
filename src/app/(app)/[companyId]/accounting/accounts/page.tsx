import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { ChartOfAccounts } from "@/features/accounting/components/ChartOfAccounts";
import { accountingService } from "@/features/accounting/service";
import { ReturnBanner } from "@/components/ReturnBanner";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function AccountsPage({ params, searchParams }: PageProps<"/[companyId]/accounting/accounts">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Accounts params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Accounts({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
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
      <ReturnBanner companyId={companyId} searchParams={searchParams} />
      <ChartOfAccounts companyId={companyId} accounts={accounts} canManage={shell.can.accounts} canImport={shell.can.accounts && shell.can.costView} />
    </div>
  );
}
