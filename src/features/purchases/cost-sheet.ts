// The cost sheet of a shipment (T013 PR 5b): what the page, its print and its file say alike. Pure; the figures are the server's, and the only sums made here are in piastres.
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import type { Tr } from "@/lib/export/route";
import type { CostLine, CostSums, ImportGroup, ImportGroupRow, KindName } from "@/types/import-costs";

const cents = (v: number) => parseUnits(String(v), 2) ?? BigInt(0);
/** A sum of amounts as text with two decimals. */
export const sumText = (xs: number[]) => unitsToFixed(xs.reduce((s, v) => s + cents(v), BigInt(0)), 2);
export const kindLabel = (k: KindName, en: boolean) => (en && k.nameEn ? k.nameEn : k.nameAr);
/** What was spent on an item beside its price: the costs on the invoice, its shares, and the freight of lost goods that moved to it or away. */
export const expensesOf = (l: CostLine) => sumText([l.extra, ...l.shares.map((s) => s.amount), l.fromLost]);

/** «أين ذهبت»: the parts that are not 0, in their order; `part` = of the one above it. Words: inventoryCost.shipment.sum.<key>. */
export type FootKey = "kept" | "onTheWay" | "claimsOpen" | "claimsAccepted" | "lost" | "claimsRefused" | "credit" | "returned" | "cents";
const FOOT: [FootKey, boolean][] = [["kept", false], ["onTheWay", true], ["claimsOpen", false], ["claimsAccepted", false], ["lost", false], ["claimsRefused", true], ["credit", false], ["returned", false], ["cents", false]];
export const footOf = (s: CostSums) => FOOT.filter(([k]) => s[k] !== 0).map(([key, part]) => ({ key, part, amount: s[key] }));

/** A group of the report of import expenses in words; `t` of inventoryCost.imports. */
export function importGroupLabel(g: ImportGroupRow, by: ImportGroup, en: boolean, t: Tr): string {
  if (g.key === "hidden") return t("hidden");
  if (g.key === "none") return t(by === "supplier" ? "noSupplier" : "none");
  if (by === "month") return `${g.key.slice(5)}/${g.key.slice(0, 4)}`;
  return typeof g.name === "string" ? g.name : g.name ? kindLabel(g.name, en) : g.key;
}
