// Server views of one stock document area: the page reads data (service), the design previews pass samples; both render these.
import { getTranslations } from "next-intl/server";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import type { WarehouseOption } from "@/types/stock";
import { WriteOffEditor } from "./WriteOffEditor";
import type { WriteOffDraftValues } from "./WriteOffEditor";
import { placeOf } from "./views-common";
import type { StockCtx } from "./views-common";

// (nav N4a round 1: each page imports its own view module, so a page ships only its own client parts)
export async function WriteOffNewView({ ctx, warehouses, defaultWarehouseId, initial, preview }: {
  ctx: StockCtx; warehouses: WarehouseOption[]; defaultWarehouseId: string; initial?: WriteOffDraftValues; preview?: Parameters<typeof WriteOffEditor>[0]["preview"];
}) {
  const t = await getTranslations("inventory.stock.writeOffs");
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("newTitle")} intro={t("intro")} />
      <WriteOffEditor today={ctx.today} companyId={ctx.companyId} warehouses={warehouses} fractions={ctx.fractions} branchNames={ctx.branchNames} place={placeOf(ctx)} canSave={ctx.can.transfer} preview={preview}
        initial={initial ?? { warehouseId: defaultWarehouseId, reason: "damaged", note: "", docDate: "", lines: [] }} />
    </Stack>
  );
}

