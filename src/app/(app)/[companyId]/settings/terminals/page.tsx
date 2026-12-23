import { getTranslations } from "next-intl/server";
import { ReturnBanner } from "@/components/ReturnBanner";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { Button } from "@/components/ui/Button";
import { QuickButtonsEditor } from "@/features/platform/components/QuickButtonsEditor";
import { TerminalsList } from "@/features/platform/components/TerminalsList";
import { platformService } from "@/features/platform/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";

export default function TerminalsPage({ params, searchParams }: PageProps<"/[companyId]/settings/terminals">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Terminals params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Terminals({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.terminals) return <NoPermission />;
  // a stopped branch may still be prepared (000006 B; review M11). The quick buttons are read under pos.use (pos_quick_buttons_select): without it the editor is not offered (nav round N4 item 6)
  const [t, terminals, buttons] = await Promise.all([getTranslations("settings"), platformService.listTerminals(companyId),
    shell.can.posUse ? platformService.quickButtons(companyId) : Promise.resolve({})]);
  const branchNames = Object.fromEntries(shell.branches.map((b) => [b.id, b.nameAr]));
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("terminals.title")}</h1>
      </div>
      {/* the shifts of the terminals and their Z reports (nav N4b item 8), for those who read pos_shifts */}
      {shell.can.posUse || shell.can.posSyncResolve ? (
        <div><Button icon="clock" href={hrefWithBranch(`/${companyId}/sales/pos-shifts`, currentBranchId(sp, shell.branches))}>{t("terminals.shifts")}</Button></div>
      ) : null}
      {/* opened from a «not approved» refusal (review N3 I-3): the way back after approving */}
      <ReturnBanner companyId={companyId} searchParams={searchParams} />
      <TerminalsList companyId={companyId} terminals={terminals} branchNames={branchNames} canUse={shell.can.posUse} />
      <QuickButtonsEditor companyId={companyId} buttons={buttons} canRead={!!shell.can.posUse}
        branches={shell.branches.map((b) => ({ id: b.id, name: b.isActive ? b.nameAr : `${b.nameAr} (${t("quick.branchStopped")})` }))} />
    </div>
  );
}
