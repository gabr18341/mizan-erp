import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { PeriodsManager } from "@/features/accounting/components/PeriodsManager";
import { fmtDate } from "@/features/accounting/components/format-lite";
import { accountingService } from "@/features/accounting/service";
import { purchasesService } from "@/features/purchases/service";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { formatMoneyText } from "@/lib/money/decimal-text";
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
  // T013 PR 4a: the import expenses of an open year that were not distributed are said before it is closed; nothing is held back (the accountant, 2 أ)
  const amount = (v: number) => formatMoneyText(String(v), "SDG", { audience: "merchant" });
  const warnings = Object.fromEntries(await Promise.all(years.filter((y) => y.status === "open").map(async (y): Promise<[string, string[]]> => {
    const res = shell.can.costView ? await purchasesService.unallocated(companyId, { date_from: y.startDate, date_to: y.endDate, limit: 1 }).catch(() => null) : null;
    if (!res?.ok) return [y.id, [t("periods.importUnread")]];
    const r = res.data;
    return [y.id, [
      ...(r.count > 0 ? [t(r.other === 0 ? "periods.importOpen" : "periods.importOpenOther", { date_to: fmtDate(r.dateTo), count: r.count, remaining: amount(r.remaining), other: amount(r.other), net: amount(r.net) })] : []),
      ...(r.allBranches ? [] : [t("periods.importBranches")]),
    ]];
  })));
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("periods.title")}</h1>
      </div>
      <ReturnBanner companyId={companyId} searchParams={searchParams} />
      <PeriodsManager companyId={companyId} years={years} yearWarnings={warnings} reportHref={shell.can.costView ? hrefWithBranch(`/${companyId}/purchases/unallocated`, currentBranchId(await searchParams, shell.branches)) : null} canClose={shell.can.periods} isOwner={shell.role === "owner"} />
    </div>
  );
}
