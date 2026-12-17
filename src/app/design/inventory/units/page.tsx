import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { getTranslations } from "next-intl/server";
import { UnitsManager } from "@/features/inventory/components/UnitsManager";
import { sampleUnits } from "../../inventory-sample";
import { sampleRate } from "../../accounting-sample";
import { sampleShell } from "../../sample";

async function Heading() {
  const t = await getTranslations("inventory.units");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{t("title")}</h1>
    </div>
  );
}

/** The units list. */
export default function UnitsPreview() {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell logos={shellLogos} data={sampleShell} rate={sampleRate}>
          <div className="mz-stack mz-stack--lg">
            <Heading />
            <UnitsManager companyId={sampleShell.company.id} units={sampleUnits} canManage preview={{}} />
          </div>
        </AppShell>
      </DesignGate>
    </Suspense>
  );
}
