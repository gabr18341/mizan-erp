import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { LabelsPrint } from "@/features/inventory/components/LabelsPrint";
import { sampleRate } from "../../accounting-sample";
import { samplePriceLists, sampleLabelEntries } from "../../inventory-sample";
import { sampleShell } from "../../sample";
import { currentBranchId } from "@/lib/branch/current-branch";

/** Barcode labels with five labels chosen. ?layout=a4-3x8 | a4-4x11 | roll-50x30 | roll-40x25; ?failed=1 shows the state after a re-pricing that failed;
 * ?live=1 re-prices through /api/inventory/lookup like the real screen (e2e answers or fails that request). */
export default function LabelsPreview({ searchParams }: PageProps<"/design/inventory/labels">) {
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
  const layout = typeof sp.layout === "string" ? sp.layout : "a4-3x8";
  const t = await getTranslations("inventory.labels");
  return (
    <AppShell logos={shellLogos} data={sampleShell} rate={sampleRate}>
      <Stack gap="lg">
        <PageHeader noPrint eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
        <LabelsPrint companyId={sampleShell.company.id} priceLists={samplePriceLists} branches={sampleShell.branches} defaultBranchId={currentBranchId(sp, sampleShell.branches)} preview={{ entries: sampleLabelEntries, layoutId: layout, failed: sp.failed === "1" ? t("failedNetwork") : undefined, live: sp.live === "1" }} />
      </Stack>
    </AppShell>
  );
}
