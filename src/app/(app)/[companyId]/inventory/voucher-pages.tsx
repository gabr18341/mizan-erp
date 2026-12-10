import { notFound } from "next/navigation";
import { WithReturn } from "@/components/ReturnBanner";
import { NoPermission } from "@/components/NoPermission";
import { TAB_STATUS, VoucherDocView, VoucherListView, VoucherNewView } from "@/features/inventory/components/stock/views-vouchers";
import { STOCK_LIST_CAP } from "@/features/inventory/components/stock/stock-model";
import { stockService } from "@/features/inventory/service";
import type { ActionResult } from "@/lib/actions/result";
import type { VoucherDirection } from "@/types/voucher";
import { defaultWarehouse, isUuid, stockCtx, tabOf } from "./stock-ctx";

// The three pages of a voucher direction (list, new, one voucher), shared by issue-vouchers/ and receipt-vouchers/. Reads go through the
// voucher RPCs, which scope the branches and give a cost only to a member who holds inventory.cost.view.
type Sp = Record<string, string | string[] | undefined>;

/** A failed read: no permission / outside the branches show the no-access page, a missing voucher the not-found page; anything else is an error page (never a raw message). */
function refused(res: ActionResult<unknown>): React.ReactNode {
  if (res.ok) return null;
  if (res.code === "NOT_FOUND") notFound();
  if (res.code === "INSUFFICIENT_PERMISSION" || res.code === "NOT_A_MEMBER" || res.code === "BRANCH_OUT_OF_SCOPE") return <NoPermission />;
  throw new Error(`voucher read failed: ${res.code}`);
}

export async function VoucherListPage({ companyId, sp, direction }: { companyId: string; sp: Sp; direction: VoucherDirection }) {
  const loaded = await stockCtx(companyId, sp, "vouchers");
  if (!loaded) return <NoPermission />;
  const tab = tabOf(sp, ["drafts", "posted", "all"] as const, "drafts");
  const asked = Array.isArray(sp.warehouse) ? sp.warehouse[0] : sp.warehouse;
  const warehouses = await stockService.warehouses(companyId);
  // the filter offers the warehouses of the current branch (all of them when none is chosen); with fewer than two it is hidden, and then a ?warehouse= in the URL is ignored
  const offered = warehouses.filter((x) => !loaded.ctx.branch || x.branchId === loaded.ctx.branch);
  const w = offered.length > 1 && asked && offered.some((x) => x.id === asked) ? asked : undefined;
  const res = await stockService.vouchers(companyId, { direction, status: TAB_STATUS[tab], branchId: loaded.ctx.branch ?? undefined, warehouseId: w, limit: STOCK_LIST_CAP });
  if (!res.ok) return refused(res);
  return <VoucherListView ctx={loaded.ctx} direction={direction} list={res.data} tab={tab} warehouses={offered} warehouseId={w ?? ""} />;
}

export async function VoucherNewPage({ companyId, sp, direction }: { companyId: string; sp: Sp; direction: VoucherDirection }) {
  const loaded = await stockCtx(companyId, sp, "vouchers");
  if (!loaded || !loaded.ctx.can.voucher) return <NoPermission />;
  const [warehouses, reasons] = await Promise.all([stockService.warehouses(companyId), stockService.voucherReasons(companyId, { direction, activeOnly: true })]);
  if (!reasons.ok) return refused(reasons);
  // opened by «استلم مخزوناً» (review N3 I-3): the way back stays offered on the new voucher and on its page after posting
  return <WithReturn companyId={companyId} sp={sp}><VoucherNewView ctx={loaded.ctx} direction={direction} warehouses={warehouses} reasons={reasons.data} defaultWarehouseId={defaultWarehouse(warehouses, loaded.shell, loaded.ctx)} /></WithReturn>;
}

export async function VoucherDocPage({ companyId, id, sp, direction }: { companyId: string; id: string; sp: Sp; direction: VoucherDirection }) {
  const loaded = await stockCtx(companyId, sp, "vouchers");
  if (!loaded) return <NoPermission />;
  if (!isUuid(id)) notFound();
  const res = await stockService.voucher(companyId, id);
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
  return <WithReturn companyId={companyId} sp={sp}><VoucherDocView ctx={loaded.ctx} doc={doc} names={names} warehouses={warehouses} reasons={offered} averages={averages} /></WithReturn>;
}
