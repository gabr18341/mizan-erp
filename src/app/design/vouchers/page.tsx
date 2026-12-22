import { useTranslations } from "next-intl";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { byDocumentBranch, documentPlace } from "@/lib/branch/document-default";
import { VouchersManager } from "@/features/accounting/components/VouchersManager";
import { sampleAccounts, sampleCashAccounts, sampleRate, sampleVouchers } from "../accounting-sample";
import { sampleShell } from "../sample";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

function Heading() {
  const t = useTranslations("accounting");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{t("vouchers.title")}</h1>
    </div>
  );
}

/** Vouchers list (receipt, payment, transfer, expense; one cancelled). `?form=1` opens the new-voucher form. */
export default function VouchersPreview({ searchParams }: PageProps<"/design/vouchers">) {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <Body searchParams={searchParams} />
      </DesignGate>
    </Suspense>
  );
}

async function Body({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const sp = await searchParams;
  const scope = branchScope(sampleShell, sp, "/design/vouchers");
  const vouchers = scope ? sampleVouchers.filter((v) => v.branchId === scope.branchId || sampleCashAccounts.some((b) => b.id === v.toCashAccountId && b.branchId === scope.branchId)) : sampleVouchers;
  return (
    <AppShell logos={shellLogos} data={{ ...sampleShell, role: "accountant" }} rate={sampleRate}>
      <div className="mz-stack mz-stack--lg">
        <Heading />
        <BranchNote scope={scope} />
        <VouchersManager companyId={sampleShell.company.id} vouchers={vouchers} scope={scope} empty={scope ? <BranchEmpty scope={scope}>{null}</BranchEmpty> : undefined}
          boxes={byDocumentBranch(sampleCashAccounts, (b) => b.branchId, sampleShell.branches, scope?.branchId ?? null)} place={documentPlace(sampleShell.branches, scope?.branchId ?? null, "ar")}
          accounts={sampleAccounts} canPost initialOpen={sp.form === "1"} />
      </div>
    </AppShell>
  );
}
