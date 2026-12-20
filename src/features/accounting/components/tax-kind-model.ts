// The kind of a tax (T006 M1), pure: standard, zero-rated or exempt. tax_upsert (latest body 20270121000001) and the table checks
// (taxes_kind_check, taxes_kind_rate_check) are the authority; these rules keep the form and the report honest before a refusal.
// The rules the schema and the repository also need live in @/types/accounting (layer boundaries); they are re-exported here.
import { TAX_KINDS, taxKindLocksRate, taxKindRateAgree, toTaxKind } from "@/types/accounting";
import type { TaxKind, TaxReport, TaxSupplies } from "@/types/accounting";

export { TAX_KINDS, toTaxKind };
export const kindLocksRate = taxKindLocksRate;
export const kindRateAgree = taxKindRateAgree;

/**
 * The rate the form shows for a kind: "0" when the kind locks it, else the rate typed for the standard kind (kept while the person
 * tries another kind and comes back).
 */
export function rateForKind(kind: TaxKind, typed: string): string {
  return kindLocksRate(kind) ? "0" : typed;
}

export type SupplyLine = { side: "sales" | "purchases"; kind: TaxKind; amount: number | null };

/**
 * report_tax's supplies as lines, sales first then purchases, each in kind order. purchases null (no inventory.cost.view) gives lines
 * with amount null (the screen says why they are empty); a result from before the migration (no supplies) gives no line.
 */
export function supplyLines(supplies: TaxReport["supplies"]): SupplyLine[] {
  if (!supplies) return [];
  const side = (name: SupplyLine["side"], s: TaxSupplies | null | undefined): SupplyLine[] =>
    TAX_KINDS.map((kind) => ({ side: name, kind, amount: s ? Number(s[kind] ?? 0) : null }));
  return [...side("sales", supplies.sales), ...side("purchases", supplies.purchases)];
}
