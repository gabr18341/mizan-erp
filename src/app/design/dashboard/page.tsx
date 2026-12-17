import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { DashboardEmpty } from "@/features/platform/components/DashboardEmpty";
import type { ShellData } from "@/types/platform";
import { sampleShell } from "../sample";

/** ?perms=unavailable: the shell when the caller's permissions could not be read (I3): every hint false and the notice. */
export default function DashboardPreview({ searchParams }: PageProps<"/design/dashboard">) {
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
  const shell: ShellData = sp.perms === "unavailable"
    ? { ...sampleShell, can: Object.fromEntries(Object.keys(sampleShell.can).map((k) => [k, false])) as ShellData["can"], permissionsUnavailable: true }
    : sampleShell;
  return (
    <AppShell logos={shellLogos} data={shell}>
      <DashboardEmpty companyName={shell.company.name} />
    </AppShell>
  );
}
