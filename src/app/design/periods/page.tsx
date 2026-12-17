import { useTranslations } from "next-intl";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { PeriodsManager } from "@/features/accounting/components/PeriodsManager";
import { sampleRate, sampleYears } from "../accounting-sample";
import { sampleShell } from "../sample";

function Heading() {
  const t = useTranslations("accounting");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{t("periods.title")}</h1>
    </div>
  );
}

/** Fiscal periods as the owner sees them: ten months closed (reopen offered), two open (close offered). */
export default function PeriodsPreview() {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell logos={shellLogos} data={sampleShell} rate={sampleRate}>
          <div className="mz-stack mz-stack--lg">
            <Heading />
            <PeriodsManager companyId={sampleShell.company.id} years={sampleYears} canClose isOwner />
          </div>
        </AppShell>
      </DesignGate>
    </Suspense>
  );
}
