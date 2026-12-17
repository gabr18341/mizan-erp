import { useTranslations } from "next-intl";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { JournalEditor } from "@/features/accounting/components/JournalEditor";
import type { JournalDetail } from "@/types/accounting";
import { sampleAccounts, sampleRate } from "./accounting-sample";
import { sampleShell } from "./sample";

function Heading() {
  const t = useTranslations("accounting");
  return (
    <div>
      <Eyebrow>{t("journals.title")}</Eyebrow>
      <h1 className="mz-h-page">{t("journals.new")}</h1>
    </div>
  );
}

export function JournalPreview({ entry }: { entry: JournalDetail }) {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell logos={shellLogos} data={{ ...sampleShell, role: "accountant" }} rate={sampleRate}>
          <div className="mz-stack mz-stack--lg">
            <Heading />
            <JournalEditor companyId={sampleShell.company.id} accounts={sampleAccounts} branches={sampleShell.branches} rate={sampleRate} initial={entry} />
          </div>
        </AppShell>
      </DesignGate>
    </Suspense>
  );
}

