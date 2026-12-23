// Money on paper (unified printing): one form in each language, on every document and report. Arabic as the app writes it («1,250 ج.س», «80.00 $»),
// English with the currency's code in the same place («1,250 SDG», «80.00 USD»). Pure; a text in, no float.
import { formatMoneyText } from "@/lib/money/decimal-text";

type Currency = "SDG" | "USD";

/** The currency as the paper of that language writes it. */
export const paperCurrency = (currency: Currency, en: boolean): string => (en ? currency : currency === "SDG" ? "ج.س" : "$");

export type PaperMoney = (v: number | string | null | undefined, currency?: Currency) => string;

/** The money of a paper in one language: `const money = moneyOn(locale === "en")`. */
export const moneyOn = (en: boolean): PaperMoney => (v, currency = "SDG") =>
  `${formatMoneyText(String(v ?? 0), currency, { audience: "merchant" }).split(" ")[0]} ${paperCurrency(currency, en)}`;
