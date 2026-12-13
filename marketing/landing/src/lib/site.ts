import type { Extra } from "@/i18n/dictionaries";

/**
 * Settings read at build time. Set them as environment variables on the Vercel project
 * when the values change; the defaults are the current launch values.
 */
export const site = {
  /** Public address of this page, used for canonical links, the sitemap and social previews. */
  url: process.env.SITE_URL ?? "https://mizan-erp-sd.com",
  /** Sign-up page of the app. */
  signupUrl: process.env.SIGNUP_URL ?? "https://app.mizan-erp-sd.com/signup",
  /** Sales WhatsApp number in international form; anything that is not a digit is ignored. */
  whatsappNumber: process.env.WHATSAPP_NUMBER ?? "249961105745",
  /** The merchant survey (a Google Form), linked from the home page's survey section and the footer. Empty hides both. */
  surveyUrl: process.env.SURVEY_URL ?? "https://docs.google.com/forms/d/e/1FAIpQLSfI2IcDpKRg2x7BhqUovbrEBLFeT3rSKPlhqwPTXJj7zZEsRg/viewform",
};

/**
 * Who stands behind Mizan, for the about section, the footer and the structured data (JSON-LD) that
 * search engines and AI assistants read. Placeholders are marked TODO: replace each with the real value
 * once it exists. An empty string leaves that field out of the page and of the JSON-LD.
 */
export const org = {
  /** Every name people search for, so engines tie them to one entity. */
  alternateNames: ["Mizan ERP", "ميزان ERP", "نظام ميزان", "Mizan", "ميزان"],
  /** Registered company name. */
  legalName: process.env.ORG_LEGAL_NAME ?? "Mizan ERP",
  /** Year the product was started (taken from the © line). TODO: confirm. */
  foundingDate: "2026",
  /** Public contact email. */
  email: process.env.CONTACT_EMAIL ?? "info@mizan-erp-sd.com",
  /** ISO date this page's facts were last checked; shown on the page and sent as dateModified. */
  updated: "2026-12-07",
};

/** Official accounts, shown as icons and sent as sameAs in the JSON-LD. Add a network here only once its account exists. */
export const social: { name: string; url: string }[] = [
  { name: "Facebook", url: "https://www.facebook.com/share/1A4pxvvFUH/" },
  { name: "LinkedIn", url: "https://www.linkedin.com/company/mizan-erp/" },
  { name: "Instagram", url: "https://www.instagram.com/mizan_erp" },
];

/** Plan prices in US dollars per month, for the JSON-LD offers. Keep in step with components/pricing.tsx. */
export const plans = [
  { key: "pl1", monthly: 12, yearly: 10 },
  { key: "pl2", monthly: 29, yearly: 24 },
  { key: "pl3", monthly: 59, yearly: 49 },
] as const;

export type Links = { signup: string; whatsapp: string; survey: string };

export function links(x: Extra): Links {
  const number = site.whatsappNumber.replace(/\D/g, "");
  return {
    signup: site.signupUrl,
    whatsapp: `https://wa.me/${number}?text=${encodeURIComponent(x.waText)}`,
    survey: site.surveyUrl,
  };
}
