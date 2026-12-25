import { useTranslations } from "next-intl";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { InviteLinkCard } from "@/features/platform/components/InvitesList";
import { MembersManager } from "@/features/platform/components/MembersManager";
import { sampleBranches, sampleInviteMembers, sampleProgress, sampleShell } from "../sample";

function Heading() {
  const t = useTranslations("settings");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{t("members.title")}</h1>
    </div>
  );
}

/** `?link=sent|failed`: the card of a link just issued, whose e-mail left or did not (T010). */
async function Issued({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const { link } = await searchParams;
  if (link !== "sent" && link !== "failed") return null;
  return <InviteLinkCard companyName={sampleShell.company.name} link={{ email: "sara@example.test", url: `https://app.example.test/invite#t=${"Ab3".repeat(14)}x`, mailed: link === "sent" }} />;
}

export default function MembersPreview({ searchParams }: PageProps<"/design/members">) {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell logos={shellLogos} data={sampleShell}>
          <div className="mz-stack mz-stack--lg">
            <Heading />
            <Suspense fallback={null}><Issued searchParams={searchParams} /></Suspense>
            <MembersManager
              companyId={sampleShell.company.id}
              companyName={sampleShell.company.name}
              currentUserId={sampleShell.userId}
              members={sampleInviteMembers}
              progress={sampleProgress}
              branches={sampleBranches}
            />
          </div>
        </AppShell>
      </DesignGate>
    </Suspense>
  );
}
