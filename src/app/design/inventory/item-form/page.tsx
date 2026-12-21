import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { getTranslations } from "next-intl/server";
import { ItemForm } from "@/features/inventory/components/ItemForm";
import { sampleCategories, samplePriceLists, sampleSdg, sampleSugar, sampleTaxes, sampleUnits, sampleUsd } from "../../inventory-sample";
import { sampleRate } from "../../accounting-sample";
import { sampleShell } from "../../sample";

async function Heading({ title }: { title?: string }) {
  const t = await getTranslations("inventory.item");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{title ?? t("newTitle")}</h1>
    </div>
  );
}

/** The item page. Default: the sugar item with a carton of 24, two barcodes and prices per list; ?item=usd: a dollar item with its server-computed pound prices; ?item=new: the empty form. */
export default function ItemFormPreview({ searchParams }: PageProps<"/design/inventory/item-form">) {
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
  const which = sp.item === "usd" ? "usd" : sp.item === "new" ? "new" : "sugar";
  const detail = which === "usd" ? sampleUsd : which === "sugar" ? sampleSugar : null;
  const costT = await getTranslations("inventoryCost");
  return (
    <AppShell logos={shellLogos} data={sampleShell} rate={sampleRate}>
      <div className="mz-stack mz-stack--lg">
        <Heading title={detail?.nameAr} />
        <ItemForm
          companyId={sampleShell.company.id}
          detail={detail}
          categories={sampleCategories}
          units={sampleUnits}
          priceLists={samplePriceLists}
          taxes={sampleTaxes}
          branches={sampleShell.branches}
          canManage
          canPrices
          costVisible
          costLabels={{ avgColumn: costT("avgColumn"), lastColumn: costT("lastColumn"), title: costT("title"), avg: costT.raw("avg") as string, last: costT.raw("last") as string, none: costT("none") }}
          sdg={which === "usd" ? sampleSdg : undefined}
        />
      </div>
    </AppShell>
  );
}
