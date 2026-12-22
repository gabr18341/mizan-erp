import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Alert } from "@/components/ui/Alert";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { NoPrint, Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { DebtsList } from "@/features/sales/components/DebtsList";
import { salesService } from "@/features/sales/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function DebtsPage({ params, searchParams }: PageProps<"/[companyId]/sales/debts">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Debts params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Debts({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [locale, t, te, shell] = await Promise.all([getLocale(), getTranslations("sales"), getTranslations("exports"), getShell(companyId)]);
  if (!shell?.can.customersView) return <NoPermission />;
  // the shell's branch narrows the list, as it narrows the bell's «الديون المتأخرة» that opens it (T007c). A reminder never quotes a branch's
  // part as the debt (he may have paid at another branch): it says the whole account, read beside it
  const branch = currentBranchId(sp, shell.branches);
  const [aging, whole, customers, templates] = await Promise.all([salesService.arAging(companyId, branch), branch ? salesService.arAging(companyId, null, 5000) : undefined, salesService.customers(companyId), salesService.whatsappTemplates(companyId)]);
  const scope = branchScope(shell, sp, `/${companyId}/sales/debts`);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("debts.title")} intro={`${t("debts.intro")} ${t("debts.agingNote")}`}
        actions={aging ? <NoPrint><DownloadLink variant="button" href={`/api/sales/export/ar-aging?company=${companyId}${branch ? `&branch=${branch}` : ""}`}>{te("download")}</DownloadLink></NoPrint> : undefined} />
      {branch ? <BranchNote scope={scope}>{t("debts.branchNote", { branch: branchName(shell.branches.find((b) => b.id === branch), locale), scope: t(shell.allBranches ? "debts.scopeAll" : "debts.scopeMine") })}</BranchNote> : null}
      {aging ? (
        <DebtsList scope={scope} reminderTemplate={templates.reminder} companyId={companyId} aging={aging} whole={whole} phones={new Map(customers.map((c) => [c.id, c]))} canCollect={shell.can.receiptPost}
          canManageCustomers={!!shell.can.customersManage} canLink={shell.allBranches} branch={branch} back={hrefWithBranch(`/${companyId}/sales/debts`, branch)} />
      ) : <Alert tone="error">{t("reports.failed")}</Alert>}
    </Stack>
  );
}

const branchName = (b: { nameAr: string; nameEn?: string | null } | undefined, locale: string) => (locale === "en" && b?.nameEn ? b.nameEn : b?.nameAr ?? "");
