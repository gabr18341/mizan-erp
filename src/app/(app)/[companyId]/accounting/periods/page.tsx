import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { PeriodsManager } from "@/features/accounting/components/PeriodsManager";
import { accountingService } from "@/features/accounting/service";
import { ReturnBanner } from "@/components/ReturnBanner";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/accounting/periods">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Body params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.periods) return <NoPermission />;
  const [t, years] = await Promise.all([getTranslations("accounting"), accountingService.listFiscalYears(companyId)]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("periods.title")}</h1>
      </div>
      <ReturnBanner companyId={companyId} searchParams={searchParams} />
      <PeriodsManager companyId={companyId} years={years} canClose={shell.can.periods} isOwner={shell.role === "owner"} />
    </div>
  );
}
