import { useTranslations } from "next-intl";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { MembersManager } from "@/features/platform/components/MembersManager";
import { sampleBranches, sampleMembers, sampleShell } from "../sample";

function Heading() {
  const t = useTranslations("settings");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{t("members.title")}</h1>
    </div>
  );
}

export default function MembersPreview() {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell logos={shellLogos} data={sampleShell}>
          <div className="mz-stack mz-stack--lg">
            <Heading />
            <MembersManager
              companyId={sampleShell.company.id}
              companyName={sampleShell.company.name}
              currentUserId={sampleShell.userId}
              members={sampleMembers}
              branches={sampleBranches}
            />
          </div>
        </AppShell>
      </DesignGate>
    </Suspense>
  );
}
