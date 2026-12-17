import { useTranslations } from "next-intl";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { ChartOfAccounts } from "@/features/accounting/components/ChartOfAccounts";
import { sampleAccounts, sampleRate } from "../accounting-sample";
import { sampleShell } from "../sample";

function Heading() {
  const t = useTranslations("accounting");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{t("accounts.title")}</h1>
    </div>
  );
}

/** Chart of accounts with the «أضف حساب» dialog open under 551 (suggested code 5519). */
export default function AccountsPreview() {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell logos={shellLogos} data={{ ...sampleShell, role: "accountant" }} rate={sampleRate}>
          <div className="mz-stack mz-stack--lg">
            <Heading />
            <ChartOfAccounts companyId={sampleShell.company.id} accounts={sampleAccounts} canManage initialAdd={{ parentCode: "551" }} />
          </div>
        </AppShell>
      </DesignGate>
    </Suspense>
  );
}
