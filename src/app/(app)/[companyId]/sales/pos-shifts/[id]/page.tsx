import { notFound } from "next/navigation";
import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { z as zod } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { ShiftZView } from "@/features/pos-shifts/components/ShiftZView";
import { posShiftsService } from "@/features/pos-shifts/service";
import { platformService } from "@/features/platform/service";
import { personText } from "@/features/pos-review/components/review-messages";
import { getShell } from "../../../shell-data";

/** A shift's Z report (closed) or X report (open), report_shift_z deciding who may read it (NOT_FOUND otherwise). */
export default function ShiftPage({ params }: PageProps<"/[companyId]/sales/pos-shifts/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Shift params={params} />
    </Suspense>
  );
}

async function Shift({ params }: { params: Promise<{ companyId: string; id: string }> }) {
  const { companyId, id } = await params;
  const shell = await getShell(companyId);
  if (!shell || !(shell.can.posUse || shell.can.posSyncResolve)) return <NoPermission />;
  if (!zod.uuid().safeParse(id).success) notFound();
  const [found, people, roles, logoPath] = await Promise.all([posShiftsService.z(companyId, id), posShiftsService.people(companyId), getTranslations("roles"), platformService.logoPath(companyId)]);
  if (!found) notFound();
  const { z } = found;
  const cashier = z.cashierName ?? personText(people, z.cashierMemberId, roles);
  const closedBy = found.closedByMemberId ? personText(people, found.closedByMemberId, roles) : null;
  // the online close: pos_shift_close needs pos.use at the branch, then the shift's cashier or pos.sync.resolve (O41); the page offers it to supervisors
  const canClose = !!shell.can.posSyncResolve && !!shell.can.posUse;
  return <ShiftZView companyId={companyId} z={z} terminal={found.terminal} cashier={cashier} closedBy={closedBy} canClose={canClose} logoPath={logoPath} />;
}
