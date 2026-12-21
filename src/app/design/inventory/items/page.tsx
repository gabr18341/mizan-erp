import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { getTranslations } from "next-intl/server";
import { ItemsList } from "@/features/inventory/components/ItemsList";
import { sampleBarcodeLookup, sampleCategories, sampleItems, sampleUnits } from "../../inventory-sample";
import { sampleRate } from "../../accounting-sample";
import { sampleShell } from "../../sample";

async function Heading() {
  const t = await getTranslations("inventory.items");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{t("title")}</h1>
    </div>
  );
}

/** The items list. ?as=cashier: no cost columns and no add button (the member holds only the till permission); ?lookup=<text>: the search box with its answer. */
export default function ItemsPreview({ searchParams }: PageProps<"/design/inventory/items">) {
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
  const cashier = sp.as === "cashier";
  const lookup = typeof sp.lookup === "string" ? sp.lookup : null;
  const shell = cashier ? { ...sampleShell, role: "cashier", can: { ...sampleShell.can, itemsManage: false, pricesManage: false, costView: false, accounts: false, journal: false, periods: false, accountingSettings: false, opening: false, vouchers: false, expense: false, rates: false, reports: false, settings: false, members: false, terminals: false } } : sampleShell;
  const costT = cashier ? null : await getTranslations("inventoryCost");
  return (
    <AppShell logos={shellLogos} data={shell} rate={sampleRate}>
      <div className="mz-stack mz-stack--lg">
        <Heading />
        <ItemsList
          companyId={sampleShell.company.id}
          rows={sampleItems(!cashier)}
          costVisible={!cashier}
          costLabels={costT ? { avgColumn: costT("avgColumn"), lastColumn: costT("lastColumn"), title: costT("title"), avg: costT.raw("avg") as string, last: costT.raw("last") as string, none: costT("none") } : undefined}
          nextHref={null}
          firstHref={null}
          filters={{ category: "", kind: "", status: "active" }}
          categories={sampleCategories}
          units={sampleUnits}
          canManage={!cashier}
          baseHref="/design/inventory/items"
          preview={lookup ? { query: lookup, result: sampleBarcodeLookup } : undefined}
        />
      </div>
    </AppShell>
  );
}
