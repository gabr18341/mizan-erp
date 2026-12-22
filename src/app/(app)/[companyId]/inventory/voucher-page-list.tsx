import { NoPermission } from "@/components/NoPermission";
import { TAB_STATUS } from "@/features/inventory/components/stock/views-vouchers-common";
import { VoucherListView } from "@/features/inventory/components/stock/views-voucher-list";
import { STOCK_LIST_CAP } from "@/features/inventory/components/stock/stock-model";
import { stockService } from "@/features/inventory/service";
import { voucherPath } from "@/features/inventory/components/stock/voucher-model";
import type { VoucherDirection } from "@/types/voucher";
import { listCtx, stockCtx, tabOf } from "./stock-ctx";

import { refused } from "./voucher-pages-common";
import type { Sp } from "./voucher-pages-common";

// One page of a voucher direction, shared by issue-vouchers/ and receipt-vouchers/ (nav N4a round 1: one module per page, so each route
// ships only its own client parts).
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
  return <VoucherListView ctx={listCtx(loaded, sp, voucherPath(direction))} direction={direction} list={res.data} tab={tab} warehouses={offered} warehouseId={w ?? ""} />;
}
