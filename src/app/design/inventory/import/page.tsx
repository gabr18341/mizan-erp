import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { getTranslations } from "next-intl/server";
import { ItemsImport } from "@/features/inventory/components/ItemsImport";
import { sampleImport } from "../../inventory-sample";
import { sampleRate } from "../../accounting-sample";
import { sampleShell } from "../../sample";

async function Heading() {
  const t = await getTranslations("inventory.import");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{t("title")}</h1>
    </div>
  );
}

/** The import screen after a file was read: ?state=bad (row 3 has a decimal comma), ok (clean, apply enabled), done (the success summary). */
export default function ImportPreview({ searchParams }: PageProps<"/design/inventory/import">) {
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
  const state = sp.state === "ok" || sp.state === "done" ? sp.state : "bad";
  return (
    <AppShell logos={shellLogos} data={sampleShell} rate={sampleRate}>
      <div className="mz-stack mz-stack--lg">
        <Heading />
        <ItemsImport companyId={sampleShell.company.id} canManage preview={sampleImport(state)} />
      </div>
    </AppShell>
  );
}
