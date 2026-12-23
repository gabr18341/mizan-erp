// A new voucher: server view of the manual stock vouchers (إذن صرف / إذن إضافة): one implementation for both directions. The pages read data (service),
// the design previews pass samples; both render these. Cost appears only when the RPC gave it (cost_visible).
import { getTranslations } from "next-intl/server";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import type { WarehouseOption } from "@/types/stock";
import type { VoucherDirection, VoucherReason } from "@/types/voucher";
import { VoucherEditor } from "./VoucherEditor";
import type { VoucherDraftValues } from "./VoucherEditor";
import { placeOf } from "./views-common";
import type { StockCtx } from "./views-common";

import { costWords, introOf } from "./views-vouchers-common";

// ====================================================================== new
export async function VoucherNewView({ ctx, direction, warehouses, reasons, defaultWarehouseId, initial, preview }: {
  ctx: StockCtx; direction: VoucherDirection; warehouses: WarehouseOption[]; reasons: VoucherReason[]; defaultWarehouseId: string; initial?: VoucherDraftValues;
  preview?: Parameters<typeof VoucherEditor>[0]["preview"];
}) {
  const [t, costLabels, intro] = await Promise.all([getTranslations("inventory.stock.vouchers"), costWords(ctx.can.costView && direction === "receipt"), introOf(direction, ctx.can.costView)]);
  // a new voucher starts on the first reason a voucher can post with (else none: the person picks, and is told)
  const first = reasons.find((r) => r.isActive && r.usable) ?? reasons.find((r) => r.isActive);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t(`${direction}.newTitle`)} intro={intro} />
      <VoucherEditor today={ctx.today} companyId={ctx.companyId} direction={direction} warehouses={warehouses} reasons={reasons} fractions={ctx.fractions} branchNames={ctx.branchNames} place={placeOf(ctx)}
        canSave={ctx.can.voucher} costVisible={ctx.can.costView} costLabels={costLabels} preview={preview}
        initial={initial ?? { warehouseId: defaultWarehouseId, reasonId: first?.id ?? "", note: "", docDate: "", lines: [] }} />
    </Stack>
  );
}

