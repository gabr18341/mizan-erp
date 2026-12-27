import type { ShellPermissions } from "@/types/platform";

/** The caller's effective inventory permissions, from the shell's hints (my_effective_permissions), in a fixed order. */
export function myInventoryPermissions(can: ShellPermissions): string[] {
  const pairs: [boolean, string][] = [
    [can.stockTransfer, "inventory.transfer"], [can.stockCount, "inventory.count"], [can.stockCountPost, "inventory.count.post"],
    [can.stockAdjust, "inventory.adjust"], [can.stockOpening, "inventory.opening"], [can.costView, "inventory.cost.view"],
    [can.itemsManage, "inventory.items.manage"], [can.pricesManage, "inventory.prices.manage"],
    [can.stockVoucher, "inventory.voucher"], [can.stockVoucherPost, "inventory.voucher.post"],
    [!!can.deliveryPost, "inventory.delivery.post"], [!!can.goodsReceiptPost, "inventory.receipt.post"],
  ];
  return pairs.filter(([on]) => on).map(([, k]) => k);
}
