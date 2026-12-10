import { WithReturn } from "@/components/ReturnBanner";
import { NoPermission } from "@/components/NoPermission";
import { VoucherNewView } from "@/features/inventory/components/stock/views-voucher-new";
import { stockService } from "@/features/inventory/service";
import type { VoucherDirection } from "@/types/voucher";
import { defaultWarehouse, stockCtx } from "./stock-ctx";

import { refused } from "./voucher-pages-common";
import type { Sp } from "./voucher-pages-common";

// One page of a voucher direction, shared by issue-vouchers/ and receipt-vouchers/ (nav N4a round 1: one module per page, so each route
// ships only its own client parts).
export async function VoucherNewPage({ companyId, sp, direction }: { companyId: string; sp: Sp; direction: VoucherDirection }) {
  const loaded = await stockCtx(companyId, sp, "vouchers");
  if (!loaded || !loaded.ctx.can.voucher) return <NoPermission />;
  const [warehouses, reasons] = await Promise.all([stockService.warehouses(companyId), stockService.voucherReasons(companyId, { direction, activeOnly: true })]);
  if (!reasons.ok) return refused(reasons);
  // opened by «استلم مخزوناً» (review N3 I-3): the way back stays offered on the new voucher and on its page after posting
  return <WithReturn companyId={companyId} sp={sp}><VoucherNewView ctx={loaded.ctx} direction={direction} warehouses={warehouses} reasons={reasons.data} defaultWarehouseId={defaultWarehouse(warehouses, loaded.shell, loaded.ctx)} /></WithReturn>;
}
