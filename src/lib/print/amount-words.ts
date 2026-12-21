// An amount written in words, as printed under the totals of an invoice and on a receipt or payment voucher (unified printing). Pure,
// shared layer, no float: the amount arrives as a decimal string (2 decimals) and is read through parseUnits.
//
// Arabic follows the invoice convention «فقط … جنيه سوداني و… قرش لا غير»: the currency name is invariant after the number, the numbers are
// written in their nominative form, the thousands take their dual / plural (ألفان، ثلاثة آلاف، أحد عشر ألف).
import { parseUnits } from "@/lib/money/decimal-text";

export type WordsCurrency = "SDG" | "USD";

const AR_ONES = ["", "واحد", "اثنان", "ثلاثة", "أربعة", "خمسة", "ستة", "سبعة", "ثمانية", "تسعة"];
const AR_TEENS = ["عشرة", "أحد عشر", "اثنا عشر", "ثلاثة عشر", "أربعة عشر", "خمسة عشر", "ستة عشر", "سبعة عشر", "ثمانية عشر", "تسعة عشر"];
const AR_TENS = ["", "", "عشرون", "ثلاثون", "أربعون", "خمسون", "ستون", "سبعون", "ثمانون", "تسعون"];
const AR_HUNDREDS = ["", "مائة", "مئتان", "ثلاثمائة", "أربعمائة", "خمسمائة", "ستمائة", "سبعمائة", "ثمانمائة", "تسعمائة"];
const AR_SCALES = [
  { one: "ألف", two: "ألفان", plural: "آلاف" },
  { one: "مليون", two: "مليونان", plural: "ملايين" },
  { one: "مليار", two: "ملياران", plural: "مليارات" },
];
const AR_CURRENCY: Record<WordsCurrency, { major: string; minor: string }> = {
  SDG: { major: "جنيه سوداني", minor: "قرش" },
  USD: { major: "دولار أمريكي", minor: "سنت" },
};

const EN_ONES = ["", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen",
  "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"];
const EN_TENS = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"];
const EN_SCALES = ["thousand", "million", "billion"];
const EN_CURRENCY: Record<WordsCurrency, { major: [string, string]; minor: [string, string] }> = {
  SDG: { major: ["Sudanese pound", "Sudanese pounds"], minor: ["piastre", "piastres"] },
  USD: { major: ["US dollar", "US dollars"], minor: ["cent", "cents"] },
};

/** the largest amount written (below one trillion) */
const LIMIT = BigInt("1000000000000");

function arBelow1000(n: number): string {
  const parts: string[] = [];
  const h = Math.floor(n / 100);
  const r = n % 100;
  if (h) parts.push(AR_HUNDREDS[h]);
  if (r) {
    if (r < 10) parts.push(AR_ONES[r]);
    else if (r < 20) parts.push(AR_TEENS[r - 10]);
    else parts.push(r % 10 ? `${AR_ONES[r % 10]} و${AR_TENS[Math.floor(r / 10)]}` : AR_TENS[Math.floor(r / 10)]);
  }
  return parts.join(" و");
}

function arNumber(n: bigint): string {
  if (n === BigInt(0)) return "صفر";
  const groups: number[] = [];
  for (let v = n; v > BigInt(0); v /= BigInt(1000)) groups.push(Number(v % BigInt(1000)));
  const parts: string[] = [];
  for (let i = groups.length - 1; i >= 0; i--) {
    const g = groups[i];
    if (!g) continue;
    if (i === 0) { parts.push(arBelow1000(g)); continue; }
    const s = AR_SCALES[i - 1];
    parts.push(g === 1 ? s.one : g === 2 ? s.two : `${arBelow1000(g)} ${g % 100 >= 3 && g % 100 <= 10 ? s.plural : s.one}`);
  }
  return parts.join(" و");
}

function enBelow1000(n: number): string {
  const parts: string[] = [];
  const h = Math.floor(n / 100);
  const r = n % 100;
  if (h) parts.push(`${EN_ONES[h]} hundred`);
  if (r) parts.push(r < 20 ? EN_ONES[r] : EN_TENS[Math.floor(r / 10)] + (r % 10 ? `-${EN_ONES[r % 10]}` : ""));
  return parts.join(" ");
}

function enNumber(n: bigint): string {
  if (n === BigInt(0)) return "zero";
  const groups: number[] = [];
  for (let v = n; v > BigInt(0); v /= BigInt(1000)) groups.push(Number(v % BigInt(1000)));
  const parts: string[] = [];
  for (let i = groups.length - 1; i >= 0; i--) {
    if (!groups[i]) continue;
    parts.push(i === 0 ? enBelow1000(groups[i]) : `${enBelow1000(groups[i])} ${EN_SCALES[i - 1]}`);
  }
  return parts.join(" ");
}

/**
 * The amount in words in the document's language, or null when it cannot be read (not a decimal) or is one trillion or more. A negative
 * amount is written by its size (a refund is printed as the sum refunded).
 */
export function amountInWords(amount: string, currency: WordsCurrency, lang: "ar" | "en"): string | null {
  const cents = parseUnits(amount, 2);
  if (cents === null) return null;
  const abs = cents < BigInt(0) ? -cents : cents;
  const major = abs / BigInt(100);
  const minor = abs % BigInt(100);
  if (major >= LIMIT) return null;
  if (lang === "ar") {
    const c = AR_CURRENCY[currency];
    return `فقط ${arNumber(major)} ${c.major}${minor > BigInt(0) ? ` و${arNumber(minor)} ${c.minor}` : ""} لا غير`;
  }
  const c = EN_CURRENCY[currency];
  const words = `${enNumber(major)} ${c.major[major === BigInt(1) ? 0 : 1]}${minor > BigInt(0) ? ` and ${enNumber(minor)} ${c.minor[minor === BigInt(1) ? 0 : 1]}` : ""} only`;
  return words.charAt(0).toUpperCase() + words.slice(1);
}
