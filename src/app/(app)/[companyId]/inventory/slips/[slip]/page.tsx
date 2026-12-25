import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { SlipView } from "@/features/inventory/components/slips/views-slip";
import { stockService } from "@/features/inventory/service";
import { decodeAfter, encodeAfter, searchOf } from "@/lib/inventory/reports";
import { slipHref } from "@/lib/inventory/slips";
import { refused } from "../../voucher-pages-common";
import { readSlipPage } from "./read-slip";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/slips/[slip]">) {
  return <Suspense fallback={<RouteSkeleton variant="detail" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

/** The sales of a shift on one page; a long shift has more pages. */
const SALES = 50;

async function Body({ params, searchParams }: { params: Promise<{ companyId: string; slip: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, slip: id }, sp] = await Promise.all([params, searchParams]);
  const read = await readSlipPage(companyId, id, sp);
  if (!read.slip) return read.refusal;
  const { ctx, slip, letterhead } = read;
  if (!slip.shift) return <SlipView ctx={ctx} slip={slip} letterhead={letterhead} />;
  const after = typeof sp.after === "string" ? decodeAfter(sp.after) : null;
  const sales = await stockService.slips(companyId, { shiftId: slip.sourceId, warehouseId: slip.warehouseId, direction: slip.direction, limit: SALES, after });
  if (!sales.ok) return refused(sales);
  const path = slipHref(companyId, slip.id);
  const newest = searchOf(sp, {}, ["after"]);
  return <SlipView ctx={ctx} slip={slip} letterhead={letterhead} sales={{ list: sales.data,
    nextHref: sales.data.next ? `${path}?${searchOf(sp, { after: encodeAfter(sales.data.next) })}` : null, // branch-free: searchOf keeps every parameter of this address, the branch too
    firstHref: after ? (newest ? `${path}?${newest}` : path) : null }} />; // branch-free: as above
}
