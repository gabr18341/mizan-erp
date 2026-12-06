import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { CategoriesManager } from "@/features/inventory/components/CategoriesManager";
import { inventoryService } from "@/features/inventory/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params }: PageProps<"/[companyId]/inventory/categories">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Body params={params} />
    </Suspense>
  );
}

async function Body({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.inventory) return <NoPermission />;
  const t = await getTranslations("inventory.categories");
  const categories = await inventoryService.listCategories(companyId);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("title")}</h1>
      </div>
      <CategoriesManager companyId={companyId} categories={categories} canManage={shell.can.itemsManage} />
    </div>
  );
}
