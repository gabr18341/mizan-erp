import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { LabelsPrint } from "@/features/inventory/components/LabelsPrint";
import { sampleRate } from "../../accounting-sample";
import { samplePriceLists, sampleLabelEntries } from "../../inventory-sample";
import { sampleShell } from "../../sample";

/** Barcode labels with five labels chosen. ?layout=a4-3x8 | a4-4x11 | roll-50x30 | roll-40x25. */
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
    <AppShell data={sampleShell} rate={sampleRate}>
      <div className="mz-stack mz-stack--lg">
        <div className="mz-no-print">
          <Eyebrow>{t("eyebrow")}</Eyebrow>
          <h1 className="mz-h-page">{t("title")}</h1>
          <p className="mz-body">{t("intro")}</p>
        </div>
        <LabelsPrint companyId={sampleShell.company.id} priceLists={samplePriceLists} preview={{ entries: sampleLabelEntries, layoutId: layout }} />
      </div>
    </AppShell>
  );
}
