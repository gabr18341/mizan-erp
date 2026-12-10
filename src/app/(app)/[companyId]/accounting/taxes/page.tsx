import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { TaxesManager } from "@/features/accounting/components/TaxesManager";
import { accountingService } from "@/features/accounting/service";
import { ReturnBanner } from "@/components/ReturnBanner";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/accounting/taxes">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Body params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.accountingSettings) return <NoPermission />;
  const [t, taxes, accounts] = await Promise.all([
    getTranslations("accounting"),
    accountingService.listTaxes(companyId),
    accountingService.listAccounts(companyId),
  ]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("taxes.title")}</h1>
      </div>
      <ReturnBanner companyId={companyId} searchParams={searchParams} />
      <TaxesManager companyId={companyId} taxes={taxes} accounts={accounts} canManage={shell.can.accountingSettings} />
    </div>
  );
}
