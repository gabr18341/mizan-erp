import { ar, en, type StringKey } from "./strings";

export const locales = ["ar", "en"] as const;
export type Locale = (typeof locales)[number];
export const defaultLocale: Locale = "ar";

export const hasLocale = (value: string): value is Locale => (locales as readonly string[]).includes(value);

export type Strings = Record<StringKey, string>;

/** Content that is a list or a sentence for a link, rather than a single label. */
export type Extra = {
  dir: "rtl" | "ltr";
  metaTitle: string;
  metaDescription: string;
  /** Alt text of the share image (public/og-<lang>.png). */
  ogImageAlt: string;
  /** Label and accessible name of the link to the other language. */
  switchLabel: string;
  switchAria: string;
  /** Skip link to the main content, for keyboard users. */
  skipLabel: string;
  /** Pre-filled WhatsApp message. */
  waText: string;
  segments: string[];
  /** Journal chips that drop into the hero scale: debit and credit, gold one first. */
  debit: [string, string];
  credit: [string, string];
};

const extra: Record<Locale, Extra> = {
  ar: {
    dir: "rtl",
    metaTitle: "ميزان | Mizan",
    metaDescription: "ميزان: مبيعات، نقطة بيع، مخازن، حسابات ورواتب في نظام سحابي واحد صُمم للسوق السوداني.",
    ogImageAlt: "شعار ميزان وتحته: تجارتك كلها، في ميزان واحد.",
    switchLabel: "EN",
    switchAria: "Switch to English",
    skipLabel: "تخطَّ إلى المحتوى",
    waText: "مرحباً، أريد معرفة المزيد عن ميزان.",
    segments: ["سوبرماركت", "صيدلية", "تاجر جملة", "بقالة", "مخبز", "محل ملابس", "أدوات كهربائية", "مواد بناء"],
    debit: ["نقدية 85,000", "مخزون 240,000"],
    credit: ["مبيعات 85,000", "مورد 240,000"],
  },
  en: {
    dir: "ltr",
    metaTitle: "Mizan | Business management",
    metaDescription:
      "Mizan: sales, point of sale, inventory, accounting and payroll in one cloud system built for the Sudanese market.",
    ogImageAlt: "The Mizan logo above the tagline: Your whole business, on one balance.",
    switchLabel: "عربي",
    switchAria: "التبديل إلى العربية",
    skipLabel: "Skip to content",
    waText: "Hello, I would like to know more about Mizan.",
    segments: ["Supermarkets", "Pharmacies", "Wholesalers", "Groceries", "Bakeries", "Clothing stores", "Electronics", "Building supplies"],
    debit: ["Cash 85,000", "Stock 240,000"],
    credit: ["Sales 85,000", "Supplier 240,000"],
  },
};

export type Dictionary = { lang: Locale; t: Strings; x: Extra };

export function getDictionary(lang: Locale): Dictionary {
  return { lang, t: lang === "ar" ? ar : en, x: extra[lang] };
}

/** Path of the page in a language: Arabic lives at the site root. */
export const localePath = (lang: Locale) => (lang === defaultLocale ? "/" : `/${lang}`);
