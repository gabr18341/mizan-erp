import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { ExpenseForm } from "@/features/accounting/components/ExpenseForm";
import { RecentExpenses } from "@/features/accounting/components/RecentExpenses";
import { merchantExpenseAccounts } from "@/features/accounting/components/expense-kinds";
import { accountingService } from "@/features/accounting/service";
import { hrService } from "@/features/hr/service";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { byDocumentBranch, documentPlace } from "@/lib/branch/document-default";
import { getShell } from "../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function ExpensePage({ params, searchParams }: PageProps<"/[companyId]/expense">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Expense params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Expense({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.expense) return <NoPermission />;
  const current = currentBranchId(sp, shell.branches);
  const [t, accounts, boxes, recent, payroll] = await Promise.all([
    getTranslations("expense"),
    accountingService.listAccounts(companyId),
    accountingService.listCashAccounts(companyId),
    accountingService.recentExpenses(companyId, current),
    // H20: the employees paid through a payroll (what this member can read under RLS)
    hrService.hasPayroll(companyId),
  ]);
  const scope = branchScope(shell, sp, `/${companyId}/expense`);
  const place = documentPlace(shell.branches, current, await getLocale());
  return (
    <div className="mz-stack mz-stack--lg" style={{ maxWidth: 560 }}>
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("title")}</h1>
        <p className="mz-body">{t("intro")}</p>
      </div>
      <ExpenseForm listBranch={scope?.branchId ?? null} companyId={companyId} boxes={byDocumentBranch(boxes.filter((b) => b.isActive), (b) => b.branchId, shell.branches, current)} place={place} kinds={merchantExpenseAccounts(accounts, shell.can.costView)}
        payrollHint={payroll ? { href: shell.can.hrPayrollView ? hrefWithBranch(`/${companyId}/hr/payroll`, current) : null } : null} />
      <RecentExpenses companyId={companyId} branch={current} items={recent} accounts={accounts} note={<BranchNote scope={scope} />} empty={scope ? <BranchEmpty scope={scope}>{null}</BranchEmpty> : undefined} />
    </div>
  );
}
