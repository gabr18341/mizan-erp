// The quantity rules of a stock line (T003 Task 9b, R47, R54, O22), apart from the rest of stock-model so a line editor ships only these
// (bundle budget, nav round N4a round 1). stock-model re-exports them.
import { parseQuantity } from "@/lib/money/numerals";

/** Decimal places a quantity may have: weighed items 3 (kg to the gram); every other item is capped at 3 too for now (ruling R47). */
/** The decimals of a quantity in a unit the page does not know (the server decides, O22). */
export const QTY_DECIMALS = 3;
/**
 * O22: the decimals a quantity box takes in a unit — 0 when the unit does not allow fractions (a piece, a carton), 3 when it does
 * (kilo, litre); a weighed item takes 3 in its base unit whatever the flag. `fractions` maps unit id -> allows_fractions; a unit that is
 * not in it keeps QTY_DECIMALS (the server's fraction_not_allowed is the rule).
 */
export function qtyDecimalsFor(item: { isWeighed: boolean; baseUnitId: string | null }, unitId: string, fractions: Record<string, boolean>): number {
  if (item.isWeighed && item.baseUnitId === unitId) return 3;
  if (!(unitId in fractions)) return QTY_DECIMALS;
  return fractions[unitId] ? 3 : 0;
}

/**
 * R54, the client mirror of the server's fraction_base_qty (private.qty_fraction_check stays the rule): on a base unit that does not allow
 * fractions, a quantity entered in another unit must be whole once converted (qty x factor; a weighed item: at most 3 decimals). Null when
 * fine or when the page does not know enough (no factor, the base unit's flag unknown, text that is not a number yet).
 */
export function baseQtyIssue(item: { isWeighed: boolean; baseUnitId: string | null }, unitId: string, factor: string | undefined, qty: string,
  fractions: Record<string, boolean>): { baseQty: string } | null {
  if (!item.baseUnitId || unitId === item.baseUnitId || factor === undefined || fractions[item.baseUnitId] !== false) return null;
  if (!/^\d+(\.\d+)?$/.test(qty) || !/^\d+(\.\d+)?$/.test(factor)) return null;
  const b = mulDec(qty, factor);
  const [, frac = ""] = b.split(".");
  const ok = frac.length === 0 || (item.isWeighed && frac.length <= 3);
  return ok ? null : { baseQty: b };
}

/** exact product of two plain decimals as a plain decimal (no binary rounding: 0.3 x 24 = 7.2), trailing zeros dropped */
function mulDec(a: string, b: string): string {
  const [ai, af = ""] = a.split(".");
  const [bi, bf = ""] = b.split(".");
  const p = (BigInt(ai + af) * BigInt(bi + bf)).toString();
  const scale = af.length + bf.length;
  const padded = p.padStart(scale + 1, "0");
  const int = padded.slice(0, padded.length - scale) || "0";
  const frac = padded.slice(padded.length - scale).replace(/0+$/, "");
  return frac ? `${BigInt(int).toString()}.${frac}` : BigInt(int).toString();
}

/**
 * A typed quantity as the server stores it and reads it back (I4-1): the parsed plain decimal (R41a), then numeric's text without
 * leading zeros ("06" -> "6", "00.5" -> "0.5") and plain() without trailing zeros ("6.500" -> "6.5"). An unreadable one is kept
 * apart ("?" + as typed), so it never equals a saved figure.
 */
export function storedQty(v: string): string {
  const q = parseQuantity(v);
  if (!q.ok) return `?${v}`;
  return q.value.replace(/^0+(?=\d)/, "").replace(/(\.\d*?)0+$/, "$1").replace(/\.$/, "");
}
