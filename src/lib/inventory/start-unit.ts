import type { LookupItem, LookupUnit, LookupUse } from "@/types/inventory";

/**
 * The unit a picked item's line starts in: the unit whose barcode was read; else the item's default unit for a sale or a purchase (T009); else the base unit
 * (what a match by code or name answers with); else the first. undefined = the item has no unit.
 */
export function startUnit(item: Pick<LookupItem, "match" | "matchedItemUnitId" | "saleUnitId" | "purchaseUnitId" | "units">, use: LookupUse): LookupUnit | undefined {
  const matched = item.units.find((u) => u.itemUnitId === item.matchedItemUnitId);
  const own = use === "sale" ? item.saleUnitId : item.purchaseUnitId;
  return (item.match === "barcode" ? matched : undefined) ?? (own ? item.units.find((u) => u.unitId === own) : undefined) ?? matched ?? item.units.find((u) => Number(u.factor) === 1) ?? item.units[0];
}
