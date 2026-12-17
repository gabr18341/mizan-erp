import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { ExpenseForm } from "@/features/accounting/components/ExpenseForm";
import { RecentExpenses } from "@/features/accounting/components/RecentExpenses";
import { merchantExpenseAccounts } from "@/features/accounting/components/expense-kinds";
import { accountingService } from "@/features/accounting/service";
import { hrService } from "@/features/hr/service";
import { getShell } from "../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function ExpensePage({ params }: PageProps<"/[companyId]/expense">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Expense params={params} />
    </Suspense>
  );
}

async function Expense({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.expense) return <NoPermission />;
  const [t, accounts, boxes, recent, payroll] = await Promise.all([
    getTranslations("expense"),
    accountingService.listAccounts(companyId),
    accountingService.listCashAccounts(companyId),
    accountingService.recentExpenses(companyId),
    // H20: the employees paid through a payroll (what this member can read under RLS)
    hrService.hasPayroll(companyId),
  ]);
  return (
    <div className="mz-stack mz-stack--lg" style={{ maxWidth: 560 }}>
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("title")}</h1>
        <p className="mz-body">{t("intro")}</p>
      </div>
      <ExpenseForm companyId={companyId} boxes={boxes.filter((b) => b.isActive)} kinds={merchantExpenseAccounts(accounts)}
        payrollHint={payroll ? { href: shell.can.hrPayrollView ? `/${companyId}/hr/payroll` : null } : null} />
      <RecentExpenses items={recent} accounts={accounts} />
    </div>
  );
}
