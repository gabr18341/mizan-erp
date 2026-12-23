// An amount written in words, as printed under the totals of an invoice and on a receipt or payment voucher (unified printing). Pure,
// shared layer, no float: the amount arrives as a decimal string (2 decimals) and is read through parseUnits.
//
// Arabic follows the invoice convention «فقط … لا غير» and the grammar of counted nouns (all masculine here: جنيه، دولار، قرش، سنت، ألف، مليون):
// «جنيه سوداني واحد», «جنيهان سودانيان», «ثلاثة جنيهات سودانية», «أحد عشر جنيهاً سودانياً», «مائة جنيه سوداني»; a dual that stands right
// before the noun drops its ن («ألفا جنيه», «مائتا ألف»), and a scale after 11-99 takes the ending «ألفاً» unless the noun follows it.
import { parseUnits } from "@/lib/money/decimal-text";

export type WordsCurrency = "SDG" | "USD";

const AR_ONES = ["", "واحد", "اثنان", "ثلاثة", "أربعة", "خمسة", "ستة", "سبعة", "ثمانية", "تسعة"];
const AR_TEENS = ["عشرة", "أحد عشر", "اثنا عشر", "ثلاثة عشر", "أربعة عشر", "خمسة عشر", "ستة عشر", "سبعة عشر", "ثمانية عشر", "تسعة عشر"];
const AR_TENS = ["", "", "عشرون", "ثلاثون", "أربعون", "خمسون", "ستون", "سبعون", "ثمانون", "تسعون"];
const AR_HUNDREDS = ["", "مائة", "مائتان", "ثلاثمائة", "أربعمائة", "خمسمائة", "ستمائة", "سبعمائة", "ثمانمائة", "تسعمائة"];

/** A counted noun: alone or after a hundred or a thousand (`one`), the dual, after 3-10, after 11-99. */
type Noun = { one: string; two: string; few: string; many: string; /** the noun without its nationality, once the sentence has said it */ bare?: [string, string] };
const AR_SCALES: Noun[] = [
  { one: "ألف", two: "ألفان", few: "آلاف", many: "ألفاً" },
  { one: "مليون", two: "مليونان", few: "ملايين", many: "مليوناً" },
  { one: "مليار", two: "ملياران", few: "مليارات", many: "ملياراً" },
  { one: "تريليون", two: "تريليونان", few: "تريليونات", many: "تريليوناً" },
];
const AR_CURRENCY: Record<WordsCurrency, { major: Noun; minor: Noun }> = {
  SDG: {
    major: { one: "جنيه سوداني", two: "جنيهان سودانيان", few: "جنيهات سودانية", many: "جنيهاً سودانياً", bare: ["جنيه", "جنيهان"] },
    minor: { one: "قرش", two: "قرشان", few: "قروش", many: "قرشاً" },
  },
  USD: {
    major: { one: "دولار أمريكي", two: "دولاران أمريكيان", few: "دولارات أمريكية", many: "دولاراً أمريكياً", bare: ["دولار", "دولاران"] },
    minor: { one: "سنت", two: "سنتان", few: "سنتات", many: "سنتاً" },
  },
};

const EN_ONES = ["", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen",
  "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"];
const EN_TENS = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"];
const EN_SCALES = ["thousand", "million", "billion", "trillion"];
const EN_CURRENCY: Record<WordsCurrency, { major: [string, string]; minor: [string, string] }> = {
  SDG: { major: ["Sudanese pound", "Sudanese pounds"], minor: ["piastre", "piastres"] },
  USD: { major: ["US dollar", "US dollars"], minor: ["cent", "cents"] },
};

/** the largest amount written (below one quadrillion) */
const LIMIT = BigInt("1000000000000000");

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

/** The form of the noun a number is followed by, from the number's last two digits. */
const form = (n: number, noun: Noun): string => {
  const r = n % 100;
  return r >= 3 && r <= 10 ? noun.few : r >= 11 ? noun.many : noun.one;
};
/** «مائتان» and «ألفان» right before the noun they count: «مائتا ألف», «ألفا جنيه». */
const beforeNoun = (words: string): string => words.replace(/(مائت|ألف|مليون|مليار|تريليون)ان$/, "$1ا");

const groupsOf = (n: bigint): number[] => {
  const groups: number[] = [];
  for (let v = n; v > BigInt(0); v /= BigInt(1000)) groups.push(Number(v % BigInt(1000)));
  return groups;
};

/** A whole number with the noun it counts: «ثلاثة جنيهات سودانية», «ألفا جنيه سوداني». */
function arCount(n: bigint, noun: Noun): string {
  if (n === BigInt(0)) return `صفر ${noun.one}`;
  if (n === BigInt(1)) return `${noun.one} واحد`;
  if (n === BigInt(2)) return noun.two;
  // one and two are never read before what they count: 101 is «مائة جنيه سوداني وجنيه واحد», 1002 «ألف جنيه سوداني وجنيهان»
  const rest = n % BigInt(100);
  if (rest === BigInt(1) || rest === BigInt(2)) {
    const [one, two] = noun.bare ?? [noun.one, noun.two];
    return `${arCount(n - rest, noun)} و${rest === BigInt(1) ? `${one} واحد` : two}`;
  }
  const groups = groupsOf(n);
  const last = groups.findIndex((g) => g !== 0); // the group read last: the noun follows it
  const parts: string[] = [];
  for (let i = groups.length - 1; i >= 0; i--) {
    const g = groups[i];
    if (!g) continue;
    if (i === 0) { parts.push(arBelow1000(g)); continue; }
    const s = AR_SCALES[i - 1];
    if (g === 1) parts.push(s.one);
    else if (g === 2) parts.push(s.two);
    // the same rule for a scale: 101,000 is «مائة ألف وألف», 202,000 «مائتا ألف وألفان»
    else if (g % 100 === 1 || g % 100 === 2) parts.push(`${beforeNoun(arBelow1000(g - (g % 100)))} ${s.one}`, g % 100 === 1 ? s.one : s.two);
    // «أحد عشر ألفاً وخمسمائة جنيه», but «أحد عشر ألف جنيه»: the ending goes when the noun itself comes next
    else parts.push(`${beforeNoun(arBelow1000(g))} ${i === last && g % 100 >= 11 ? s.one : form(g, s)}`);
  }
  return `${beforeNoun(parts.join(" و"))} ${groups[0] ? form(groups[0], noun) : noun.one}`;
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
  const groups = groupsOf(n);
  const parts: string[] = [];
  for (let i = groups.length - 1; i >= 0; i--) {
    if (!groups[i]) continue;
    parts.push(i === 0 ? enBelow1000(groups[i]) : `${enBelow1000(groups[i])} ${EN_SCALES[i - 1]}`);
  }
  return parts.join(" ");
}

/**
 * The amount in words in the document's language, or null when it cannot be read (not a decimal) or is one quadrillion or more. Less than
 * one pound is the piastres alone; a negative amount says it is negative («سالب»), so the words never read as money due the other way.
 */
export function amountInWords(amount: string, currency: WordsCurrency, lang: "ar" | "en"): string | null {
  const cents = parseUnits(amount, 2);
  if (cents === null) return null;
  const negative = cents < BigInt(0);
  const abs = negative ? -cents : cents;
  const major = abs / BigInt(100);
  const minor = abs % BigInt(100);
  if (major >= LIMIT) return null;
  const whole = major > BigInt(0) || minor === BigInt(0); // «خمسون قرشاً», not «صفر جنيه وخمسون قرشاً»
  if (lang === "ar") {
    const c = AR_CURRENCY[currency];
    const words = [whole ? arCount(major, c.major) : null, minor > BigInt(0) ? arCount(minor, c.minor) : null].filter(Boolean).join(" و");
    return `فقط ${negative ? "سالب " : ""}${words} لا غير`;
  }
  const c = EN_CURRENCY[currency];
  const count = (n: bigint, [one, many]: [string, string]) => `${enNumber(n)} ${n === BigInt(1) ? one : many}`;
  const words = `${negative ? "minus " : ""}${[whole ? count(major, c.major) : null, minor > BigInt(0) ? count(minor, c.minor) : null].filter(Boolean).join(" and ")} only`;
  return words.charAt(0).toUpperCase() + words.slice(1);
}
