import { notFound } from "next/navigation";
import { WithReturn } from "@/components/ReturnBanner";
import { NoPermission } from "@/components/NoPermission";
import { VoucherDocView } from "@/features/inventory/components/stock/views-voucher-doc";
import { stockService } from "@/features/inventory/service";
import type { VoucherDirection } from "@/types/voucher";
import { isUuid, stockCtx } from "./stock-ctx";
import { WithSlips } from "../with-slips";
import { companyLetterhead } from "../print-letterhead";

import { refused } from "./voucher-pages-common";
import type { Sp } from "./voucher-pages-common";

// One page of a voucher direction, shared by issue-vouchers/ and receipt-vouchers/ (nav N4a round 1: one module per page, so each route
// ships only its own client parts).
export async function VoucherDocPage({ companyId, id, sp, direction }: { companyId: string; id: string; sp: Sp; direction: VoucherDirection }) {
  const loaded = await stockCtx(companyId, sp, "vouchers");
  if (!loaded) return <NoPermission />;
  if (!isUuid(id)) notFound();
  const [res, letterhead] = await Promise.all([stockService.voucher(companyId, id), companyLetterhead(companyId)]);
  if (!res.ok) return refused(res);
  const doc = res.data;
  // an issue voucher is not opened under the receipt screens (and the other way round)
  if (doc.direction !== direction) notFound();
  const editable = doc.status === "draft" && loaded.ctx.can.voucher;
  const [names, warehouses, reasons, averages] = await Promise.all([
    stockService.names(companyId, { itemIds: doc.lines.map((l) => l.itemId), batchIds: doc.lines.flatMap((l) => (l.batchId ? [l.batchId] : [])) }),
    editable ? stockService.warehouses(companyId) : Promise.resolve([]),
    editable ? stockService.voucherReasons(companyId, { direction }) : Promise.resolve(null),
    // a cost holder's receipt draft starts each line's cost from the item's average
    editable && direction === "receipt" && doc.costVisible ? stockService.itemAverageCosts(companyId, doc.lines.map((l) => l.itemId)) : Promise.resolve(null),
  ]);
  if (reasons && !reasons.ok) return refused(reasons);
  // the editor offers the active reasons of the direction, and the voucher's own reason even when it has been stopped since
  const offered = (reasons?.data ?? []).filter((r) => r.isActive || r.id === doc.reasonId);
  return <WithReturn companyId={companyId} sp={sp}><WithSlips companyId={companyId} sp={sp} sourceId={doc.id} moved={doc.status === "posted"}><VoucherDocView ctx={loaded.ctx} doc={doc} names={names} warehouses={warehouses} reasons={offered} averages={averages} letterhead={letterhead} /></WithSlips></WithReturn>;
}
