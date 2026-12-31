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
  /** Search phrases the page answers; sent as meta keywords (Bing reads them, Google ignores them). */
  keywords: string[];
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
    metaTitle: "ميزان Mizan ERP | نظام ERP سحابي للمحاسبة ونقطة البيع في السودان",
    metaDescription: "ميزان (Mizan ERP) نظام ERP سحابي عربي للسودان: نقطة بيع تعمل بلا إنترنت، مبيعات، مخازن، مشتريات، حسابات ورواتب في نظام واحد. فواتير على واتساب وأسعار تتبع الدولار. جرّبه 14 يوماً مجاناً.",
    keywords: ["ميزان", "نظام ميزان", "Mizan ERP", "نظام ERP", "انظمة ERP", "نظام ERP في السودان", "برنامج محاسبة", "برنامج محاسبة سوداني", "نقطة بيع", "برنامج كاشير", "نظام إدارة مخازن", "برنامج فواتير", "نظام رواتب"],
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
    metaTitle: "Mizan ERP | Cloud ERP, POS and accounting software for Sudan",
    metaDescription:
      "Mizan ERP is a cloud ERP for Sudan: an offline point of sale, sales, inventory, purchases, accounting and payroll in one Arabic and English system. WhatsApp invoices, dollar-linked prices, 14-day free trial.",
    keywords: ["Mizan ERP", "Mizan", "ERP Sudan", "cloud ERP", "ERP system", "accounting software Sudan", "POS software Sudan", "offline point of sale", "inventory management", "payroll software", "Arabic ERP"],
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

/** Path of the product tour in a language: /tour for Arabic, /en/tour for English. */
export const tourPath = (lang: Locale) => (lang === defaultLocale ? "/tour" : `/${lang}/tour`);

/** Path of the About page in a language: /about for Arabic, /en/about for English. */
export const aboutPath = (lang: Locale) => (lang === defaultLocale ? "/about" : `/${lang}/about`);

/** Path of the Contact page in a language: /contact for Arabic, /en/contact for English. */
export const contactPath = (lang: Locale) => (lang === defaultLocale ? "/contact" : `/${lang}/contact`);

/** Path of the ERP course page in a language: /course for Arabic, /en/course for English. */
export const coursePath = (lang: Locale) => (lang === defaultLocale ? "/course" : `/${lang}/course`);

/** Path of any page of the site in a language. */
export const pagePath = (page: "home" | "tour" | "about" | "contact" | "course", lang: Locale) =>
  page === "tour" ? tourPath(lang) : page === "about" ? aboutPath(lang) : page === "contact" ? contactPath(lang) : page === "course" ? coursePath(lang) : localePath(lang);
