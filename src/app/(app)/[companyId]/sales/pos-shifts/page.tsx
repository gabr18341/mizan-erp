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
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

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
  const one = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v) ?? "";
  const [rawAt, rawId] = [one(sp.before), one(sp.before_id)];
  // a well-formed time (no quote can reach the filter) and a uuid, or no cursor at all
  const before = /^[0-9T:.+\-Z ]{10,40}$/.test(rawAt) && !Number.isNaN(Date.parse(rawAt)) && /^[0-9a-f-]{36}$/i.test(rawId) ? { openedAt: rawAt, id: rawId } : null;
  const [rows, people] = await Promise.all([posShiftsService.list(companyId, branchId, before), posShiftsService.people(companyId)]);
  const base = `/${companyId}/sales/pos-shifts`;
  const last = rows.at(-1);
  const scope = branchScope(shell, sp, base);
  const paging = {
    here: hrefWithBranch(before ? `${base}?before=${encodeURIComponent(before.openedAt)}&before_id=${before.id}` : base, branchId),
    firstHref: before ? hrefWithBranch(base, branchId) : null,
    nextHref: rows.length >= SHIFT_LIST_CAP && last ? hrefWithBranch(`${base}?before=${encodeURIComponent(last.openedAt)}&before_id=${last.id}`, branchId) : null,
  };
  const branchNames = Object.fromEntries(shell.branches.map((b) => [b.id, locale === "en" && b.nameEn ? b.nameEn : b.nameAr]));
  const posHref = shell.can.posUse ? hrefWithBranch(`/${companyId}/pos`, branchId) : null;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={ts("eyebrow")} title={t("title")} intro={t("intro")}
        actions={<Row>
          {posHref ? <Button variant="primary" icon="terminal" href={posHref}>{t("openPos")}</Button> : null}
          {shell.can.posSyncResolve ? <Button href={hrefWithBranch(`/${companyId}/sales/pos-review`, branchId)}>{t("openReview")}</Button> : null}
        </Row>} />
      <ReturnBanner companyId={companyId} searchParams={sp} />
      <BranchNote scope={scope} />
      <ShiftList scope={scope} companyId={companyId} rows={rows} people={people} branchId={branchId} branchNames={branchNames} posHref={posHref} paging={paging} />
    </Stack>
  );
}
