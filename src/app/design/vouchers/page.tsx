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
  return (
    <AppShell logos={shellLogos} data={{ ...sampleShell, role: "accountant" }} rate={sampleRate}>
      <div className="mz-stack mz-stack--lg">
        <Heading />
        <VouchersManager companyId={sampleShell.company.id} vouchers={sampleVouchers} boxes={byDocumentBranch(sampleCashAccounts, (b) => b.branchId, sampleShell.branches, null)} place={documentPlace(sampleShell.branches, null, "ar")}
          accounts={sampleAccounts} canPost initialOpen={sp.form === "1"} />
      </div>
    </AppShell>
  );
}
