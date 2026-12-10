import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { TerminalsList } from "@/features/platform/components/TerminalsList";
import { platformService } from "@/features/platform/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function TerminalsPage({ params }: PageProps<"/[companyId]/settings/terminals">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Terminals params={params} />
    </Suspense>
  );
}

async function Terminals({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.terminals) return <NoPermission />;
  const [t, terminals] = await Promise.all([getTranslations("settings"), platformService.listTerminals(companyId)]);
  const branchNames = Object.fromEntries(shell.branches.map((b) => [b.id, b.nameAr]));
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("terminals.title")}</h1>
      </div>
      <TerminalsList companyId={companyId} terminals={terminals} branchNames={branchNames} canUse={shell.can.posUse} />
    </div>
  );
}
