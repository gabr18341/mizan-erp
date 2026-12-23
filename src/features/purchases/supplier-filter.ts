// The kind, country and category the suppliers' list and reports are narrowed to (T009), as their address carries them. Pure.
export type SupplierFilterValues = { kind: string; country: string; categoryId: string };
const one = (v: string | string[] | undefined) => (typeof v === "string" ? v : "");
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** T009: the kind, country and category a list or a report of suppliers is narrowed to, from its address; anything else is no filter. */
export function supplierFilters(get: (k: string) => string | string[] | undefined): SupplierFilterValues {
  const kind = one(get("kind")), country = one(get("country")), category = one(get("category"));
  return { kind: kind === "local" || kind === "imported" ? kind : "", country: /^[A-Z]{2}$/.test(country) ? country : "", categoryId: UUID.test(category) ? category : "" };
}
export const supplierFilterQuery = (f: SupplierFilterValues) => `${f.kind ? `&kind=${f.kind}` : ""}${f.country ? `&country=${f.country}` : ""}${f.categoryId ? `&category=${f.categoryId}` : ""}`;
