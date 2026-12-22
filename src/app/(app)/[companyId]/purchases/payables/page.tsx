import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert } from "@/components/ui/Alert";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { KpiCard, KpiGrid } from "@/components/ui/KpiCard";
import { NoPrint, Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { PayablesTable } from "@/features/purchases/components/PurchaseLists";
import { money } from "@/features/purchases/components/format";
import { purchasesService } from "@/features/purchases/service";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { purchaseShell } from "../purchases-ctx";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function PayablesPage({ params, searchParams }: PageProps<"/[companyId]/purchases/payables">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Payables params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «علينا للموردين» (PRD 07 §5): per currency what we owe and what is due within 7 days, then each supplier with «سدّد». */
async function Payables({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!(c.purchasePayment || c.suppliersManage));
  if (refusal || !shell) return refusal;
  const [t, te] = await Promise.all([getTranslations("purchases.payables"), getTranslations("exports")]);
  const branch = currentBranchId(sp, shell.branches);
  const aging = await purchasesService.apAging(companyId, { branchIds: branch ? [branch] : undefined });
  if (!aging) return <Alert tone="error">{t("failed")}</Alert>;
  const per = new Map<string, { balance: number; due7: number; overdue: number }>();
  for (const r of aging.rows) {
    const x = per.get(r.currency) ?? { balance: 0, due7: 0, overdue: 0 };
    per.set(r.currency, { balance: x.balance + Math.max(r.balance, 0), due7: x.due7 + r.due_7d, overdue: x.overdue + r.overdue });
  }
  const scope = branchScope(shell, sp, `/${companyId}/purchases/payables`);
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")}
        actions={<NoPrint><DownloadLink variant="button" href={`/api/purchases/export/ap-aging?company=${companyId}${branch ? `&branch=${branch}` : ""}`}>{te("download")}</DownloadLink></NoPrint>} />
      <BranchNote scope={scope} />
      <KpiGrid label={t("title")}>
        {[...per.entries()].map(([cur, v]) => (
          <KpiCard key={cur} label={t("totalOf", { currency: cur })} value={money(v.balance, cur as "SDG" | "USD")} icon="bank" testId={`payables-total-${cur}`}
            tone={v.overdue > 0 ? "warn" : undefined} hint={t("dueHint", { due: money(v.due7, cur as "SDG" | "USD"), overdue: money(v.overdue, cur as "SDG" | "USD") })} />
        ))}
      </KpiGrid>
      {aging.truncated ? <Alert tone="info">{t("truncated")}</Alert> : null}
      <PayablesTable scope={scope} companyId={companyId} rows={aging.rows} canPay={!!shell.can.purchasePayment} branch={branch} back={hrefWithBranch(`/${companyId}/purchases/payables`, branch)} />
    </Stack>
  );
}
