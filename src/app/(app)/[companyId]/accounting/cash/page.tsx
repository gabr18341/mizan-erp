import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { CashAccountsManager } from "@/features/accounting/components/CashAccountsManager";
import { accountingService } from "@/features/accounting/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { currentBranchId, documentBranchId } from "@/lib/branch/current-branch";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function CashPage({ params, searchParams }: PageProps<"/[companyId]/accounting/cash">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Cash params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Cash({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.accounts && !shell?.can.vouchers) return <NoPermission />;
  const back = safeReturnPath(sp[RETURN_PARAM], companyId);
  const branch = currentBranchId(sp, shell.branches);
  const scope = branchScope(shell, sp, `/${companyId}/accounting/cash`);
  const [t, boxes] = await Promise.all([getTranslations("accounting"), accountingService.listCashAccounts(companyId, branch)]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("cash.title")}</h1>
      </div>
      {/* sent here to add a box (the sale form's «أضف خزينة دولار», nav round N1): the way back (principle 2) */}
      {back ? <Alert tone="info" action={<Button href={back}>{t("cash.returnBack")}</Button>}>{t("cash.returnHint")}</Alert> : null}
      <BranchNote scope={scope} />
      <CashAccountsManager scope={scope} empty={scope ? <BranchEmpty scope={scope}>{null}</BranchEmpty> : undefined} companyId={companyId} boxes={boxes} branches={shell.branches} defaultBranchId={documentBranchId(branch, shell.branches)} canManage={shell.can.accounts} />
    </div>
  );
}
