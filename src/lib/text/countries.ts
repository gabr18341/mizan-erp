// The countries a supplier may be in: ISO 3166-1 alpha-2 codes (what the database keeps), named in the reader's language by the platform's own list
// (Intl.DisplayNames). Read on the server and passed to the page: a browser may spell a name another way, and the two must not differ.

const CODES = "AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT BV BW BY BZ CA CC CD CF CG CH CI CK CL CM CN CO CR CU CV CW CX CY CZ DE DJ DK DM DO DZ EC EE EG EH ER ES ET FI FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO JP KE KG KH KI KM KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY QA RE RO RS RU RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US UY UZ VA VC VE VG VI VN VU WF WS YE YT ZA ZM ZW".split(" ");
/** Where Sudan's merchants buy most, before the rest. */
const FIRST = ["SD", "EG", "SA", "AE", "CN", "TR", "IN"];

export type CountryOption = { value: string; label: string };

/** The name of a country code in a language; the code itself when it has none. */
export function countryName(code: string, locale: string): string {
  try {
    return new Intl.DisplayNames([locale === "en" ? "en" : "ar"], { type: "region" }).of(code) ?? code;
  } catch {
    return code;
  }
}

/** Every country, the usual ones first, then by name. */
export function countryOptions(locale: string): CountryOption[] {
  const of = (value: string) => ({ value, label: countryName(value, locale) });
  const rest = CODES.filter((c) => !FIRST.includes(c)).map(of).sort((a, b) => a.label.localeCompare(b.label, locale));
  return [...FIRST.map(of), ...rest];
}

const plain = (s: string) => s.trim().toLowerCase().replace(/[أإآ]/g, "ا").replace(/ة/g, "ه").replace(/ى/g, "ي").replace(/[\u064b-\u0652ـ]/g, "").replace(/\s+/g, " ");
let byName: Map<string, string> | null = null;

/** The code of a country written in a file: its code, or its Arabic or English name. A name not known comes back as written (the server refuses it). */
export function countryCode(text: string): string {
  byName ??= new Map(CODES.flatMap((c) => [[c.toLowerCase(), c], [plain(countryName(c, "ar")), c], [plain(countryName(c, "en")), c]]));
  return byName.get(plain(text)) ?? text;
}
