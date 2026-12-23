// Server views of one stock document area: the page reads data (service), the design previews pass samples; both render these.
import { getTranslations } from "next-intl/server";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import type { WarehouseOption } from "@/types/stock";
import { TransferEditor } from "./TransferEditor";
import type { TransferDraftValues } from "./TransferEditor";
import { placeOf } from "./views-common";
import type { StockCtx } from "./views-common";

// (nav N4a round 1: each page imports its own view module, so a page ships only its own client parts)
export async function TransferNewView({ ctx, warehouses, destinations, defaultWarehouseId, initial, preview }: {
  ctx: StockCtx; warehouses: WarehouseOption[]; destinations: WarehouseOption[]; defaultWarehouseId: string; initial?: TransferDraftValues; preview?: Parameters<typeof TransferEditor>[0]["preview"];
}) {
  const t = await getTranslations("inventory.stock.transfers");
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("newTitle")} />
      <TransferEditor today={ctx.today} companyId={ctx.companyId} warehouses={warehouses} destinations={destinations} fractions={ctx.fractions} branchNames={ctx.branchNames} place={placeOf(ctx)} canSave={ctx.can.transfer} preview={preview}
        initial={initial ?? { sourceWarehouseId: defaultWarehouseId, destWarehouseId: "", staged: false, note: "", docDate: "", lines: [] }} />
    </Stack>
  );
}

