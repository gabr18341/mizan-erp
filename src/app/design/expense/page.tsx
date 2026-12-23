import { useTranslations } from "next-intl";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { byDocumentBranch, documentPlace } from "@/lib/branch/document-default";
import { ExpenseForm } from "@/features/accounting/components/ExpenseForm";
import { RecentExpenses } from "@/features/accounting/components/RecentExpenses";
import { merchantExpenseAccounts } from "@/features/accounting/components/expense-kinds";
import { sampleAccounts, sampleCashAccounts, sampleRecentExpenses, sampleStaleRate } from "../accounting-sample";
import { sampleShell } from "../sample";

function Heading() {
  const t = useTranslations("expense");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{t("title")}</h1>
      <p className="mz-body">{t("intro")}</p>
    </div>
  );
}

/** The merchant's «دفعت مصروف» with «آخر العمليات», under a dollar rate older than 24 hours (warn banner). */
export default function ExpensePreview() {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell logos={shellLogos} data={sampleShell} rate={sampleStaleRate}>
          <div className="mz-stack mz-stack--lg" style={{ maxWidth: 560 }}>
            <Heading />
            <ExpenseForm companyId={sampleShell.company.id} boxes={byDocumentBranch(sampleCashAccounts.filter((b) => b.kind === "cash"), (b) => b.branchId, sampleShell.branches, null)} place={documentPlace(sampleShell.branches, null, "ar")} kinds={merchantExpenseAccounts(sampleAccounts)} />
            <RecentExpenses companyId={sampleShell.company.id} items={sampleRecentExpenses} accounts={sampleAccounts} />
          </div>
        </AppShell>
      </DesignGate>
    </Suspense>
  );
}
