// The cost column of a document line (side task SV), apart from the voucher screens' other rules (voucher-model): every stock document
// editor (DocLinesEditor) needs these few helpers, and only the voucher screens need the rest. Splitting them keeps the voucher rules out
// of the transfer and write-off pages' bundle (fix wave 6 round 1, bundle budget). voucher-model re-exports them.
import type { VoucherDirection } from "@/types/voucher";

export const COST_DECIMALS = 6;
/** The words of the cost column (messages `inventoryCost.vouchers`, server-only: read for a cost holder and passed down as props). */
export type VoucherCostLabels = { unitCost: string; average: string; unknown: string };

/** The unit-cost column exists for a receipt AND a member who holds inventory.cost.view; otherwise it is never rendered, read or sent (O27). */
export const costColumnShown = (direction: VoucherDirection, costVisible: boolean): boolean => direction === "receipt" && costVisible;

/** The fields of a voucher line the voucher editor adds to the document line (all optional: an issue uses batchId only). */
export type VoucherLineExtras = {
  batchNo?: string; expiryDate?: string;
  /** the cost as typed or prefilled, per ENTERED unit */
  unitCost?: string;
  /** true once a person typed the cost, or it came from the stored draft as an explicit cost; an untouched prefill is never sent */
  costTouched?: boolean;
  /** the item's average per BASE unit: undefined = not read (yet), null = no known cost */
  avgBase?: string | null;
};

/** a × b for non-negative plain decimals, rounded half up to `scale` decimals, trailing zeros dropped ("" when either is not a plain decimal) */
export function mulRound(a: string, b: string, scale = COST_DECIMALS): string {
  if (!/^\d+(\.\d+)?$/.test(a) || !/^\d+(\.\d+)?$/.test(b)) return "";
  const [ai, af = ""] = a.split(".");
  const [bi, bf = ""] = b.split(".");
  const p = BigInt(ai + af) * BigInt(bi + bf);
  const s = af.length + bf.length;
  const TEN = BigInt(10);
  const n = s <= scale ? p * TEN ** BigInt(scale - s) : (p + TEN ** BigInt(s - scale) / BigInt(2)) / TEN ** BigInt(s - scale);
  const t = n.toString().padStart(scale + 1, "0");
  const frac = t.slice(-scale).replace(/0+$/, "");
  return frac ? `${t.slice(0, -scale)}.${frac}` : t.slice(0, -scale);
}

/** The cost a line starts from: the average per base unit times the unit's factor ("" when no average is known). */
export const entryCost = (avgBase: string | null | undefined, factor: string | undefined): string => (avgBase && factor ? mulRound(avgBase, factor) : "");
