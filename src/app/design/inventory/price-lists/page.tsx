import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { getTranslations } from "next-intl/server";
import { PriceListsManager } from "@/features/inventory/components/PriceListsManager";
import { CAT, L, sampleCategories, samplePriceLists } from "../../inventory-sample";
import { sampleRate } from "../../accounting-sample";
import { sampleShell } from "../../sample";

async function Heading() {
  const t = await getTranslations("inventory.priceLists");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{t("title")}</h1>
    </div>
  );
}

/** Price lists; ?bulk=1 opens the bulk update at its confirmation (list «قطاعي», category «مواد غذائية», +10%, 38 prices). */
export default function PriceListsPreview({ searchParams }: PageProps<"/design/inventory/price-lists">) {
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
  return (
    <AppShell logos={shellLogos} data={sampleShell} rate={sampleRate}>
      <div className="mz-stack mz-stack--lg">
        <Heading />
        <PriceListsManager companyId={sampleShell.company.id} lists={samplePriceLists} categories={sampleCategories} canManage
          preview={sp.bulk ? { bulk: { listId: L.retail, categoryId: CAT.food, percent: "10", count: 38, uncertain: sp.bulk === "uncertain" } } : undefined} />
      </div>
    </AppShell>
  );
}
