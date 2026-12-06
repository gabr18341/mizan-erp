import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { ItemsImport } from "@/features/inventory/components/ItemsImport";
import { getShell } from "../../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params }: PageProps<"/[companyId]/inventory/items/import">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Body params={params} />
    </Suspense>
  );
}

async function Body({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.itemsManage) return <NoPermission />;
  const t = await getTranslations("inventory.import");
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("title")}</h1>
      </div>
      <ItemsImport companyId={companyId} canManage />
    </div>
  );
}
