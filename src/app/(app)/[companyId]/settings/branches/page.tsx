import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { BranchesManager } from "@/features/platform/components/BranchesManager";
import { platformService } from "@/features/platform/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function BranchesPage({ params }: PageProps<"/[companyId]/settings/branches">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Branches params={params} />
    </Suspense>
  );
}

async function Branches({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.settings) return <NoPermission />; // checked before any list is read
  const [t, branches] = await Promise.all([getTranslations("settings"), platformService.listBranches(companyId)]);
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("branches.title")}</h1>
      </div>
      <BranchesManager companyId={companyId} branches={branches} />
    </div>
  );
}
