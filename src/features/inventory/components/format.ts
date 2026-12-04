// Display helpers of the inventory screens: strings only (no decimal.js in the shared bundle).
import { fmtRate } from "@/features/accounting/components/format-lite";

/** "26500" -> "26,500"; "1.5000" -> "1.5". The RPC's numbers are only formatted, never computed. */
export const fmtNum = (v: string | number | null | undefined): string => (v === null || v === undefined || v === "" ? "—" : fmtRate(String(v)));

export const nameOf = (x: { nameAr: string; nameEn: string | null }, locale: string) => (locale === "en" && x.nameEn ? x.nameEn : x.nameAr);

/** Where the item's page lives. */
export const itemHref = (companyId: string, id: string) => `/${companyId}/inventory/items/${id}`;
