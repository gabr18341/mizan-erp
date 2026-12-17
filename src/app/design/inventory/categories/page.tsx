import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { getTranslations } from "next-intl/server";
import { CategoriesManager } from "@/features/inventory/components/CategoriesManager";
import { sampleCategories } from "../../inventory-sample";
import { sampleRate } from "../../accounting-sample";
import { sampleShell } from "../../sample";

async function Heading() {
  const t = await getTranslations("inventory.categories");
  return (
    <div>
      <Eyebrow>{t("eyebrow")}</Eyebrow>
      <h1 className="mz-h-page">{t("title")}</h1>
    </div>
  );
}

/** The category tree; ?edit=1 opens the rename dialog on «سكر وحلويات» (moving it under another category). */
export default function CategoriesPreview({ searchParams }: PageProps<"/design/inventory/categories">) {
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
  const cat = sampleCategories[1];
  return (
    <AppShell logos={shellLogos} data={sampleShell} rate={sampleRate}>
      <div className="mz-stack mz-stack--lg">
        <Heading />
        <CategoriesManager companyId={sampleShell.company.id} categories={sampleCategories} canManage preview={sp.edit === "1" ? { editing: { mode: "edit", cat } } : {}} />
      </div>
    </AppShell>
  );
}
