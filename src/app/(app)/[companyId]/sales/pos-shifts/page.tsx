import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { ReturnBanner } from "@/components/ReturnBanner";
import { Button } from "@/components/ui/Button";
import { Row, Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { ShiftList } from "@/features/pos-shifts/components/ShiftList";
import { SHIFT_LIST_CAP } from "@/features/pos-shifts/model";
import { posShiftsService } from "@/features/pos-shifts/service";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { getShell } from "../../shell-data";

/** «ورديات نقطة البيع» (nav round N4 item 8, N4b): the POS shifts of the member's branches (RLS: pos.use or pos.sync.resolve), newest first. */
export default function PosShiftsPage({ params, searchParams }: PageProps<"/[companyId]/sales/pos-shifts">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Shifts params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Shifts({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, ts, shell, locale] = await Promise.all([getTranslations("sales.posShifts"), getTranslations("sales"), getShell(companyId), getLocale()]);
  if (!shell || !(shell.can.posUse || shell.can.posSyncResolve)) return <NoPermission />;
  const branchId = currentBranchId(sp, shell.branches);
  const rawBefore = Array.isArray(sp.before) ? sp.before[0] : sp.before;
  const before = rawBefore && !Number.isNaN(Date.parse(rawBefore)) ? rawBefore : null;
  const [rows, people] = await Promise.all([posShiftsService.list(companyId, branchId, before), posShiftsService.people(companyId)]);
  const base = `/${companyId}/sales/pos-shifts`;
  const last = rows.at(-1);
  const paging = {
    firstHref: before ? hrefWithBranch(base, branchId) : null,
    nextHref: rows.length >= SHIFT_LIST_CAP && last ? hrefWithBranch(`${base}?before=${encodeURIComponent(last.openedAt)}`, branchId) : null,
  };
  const branchNames = Object.fromEntries(shell.branches.map((b) => [b.id, locale === "en" && b.nameEn ? b.nameEn : b.nameAr]));
  const posHref = shell.can.posUse ? `/${companyId}/pos` : null;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={ts("eyebrow")} title={t("title")} intro={t("intro")}
        actions={<Row>
          {posHref ? <Button variant="primary" icon="terminal" href={posHref}>{t("openPos")}</Button> : null}
          {shell.can.posSyncResolve ? <Button href={hrefWithBranch(`/${companyId}/sales/pos-review`, branchId)}>{t("openReview")}</Button> : null}
        </Row>} />
      <ReturnBanner companyId={companyId} searchParams={sp} />
      <ShiftList companyId={companyId} rows={rows} people={people} branchId={branchId} branchNames={branchNames} posHref={posHref} paging={paging} />
    </Stack>
  );
}
