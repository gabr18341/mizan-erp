import type { Extra } from "@/i18n/dictionaries";

/**
 * Settings read at build time. Set them as environment variables on the Vercel project
 * when the values change; the defaults are the current launch values.
 */
export const site = {
  /** Public address of this page, used for canonical links, the sitemap and social previews. */
  url: process.env.SITE_URL ?? "https://mizan-erp-sd.com",
  /** Sign-up page of the app. */
  signupUrl: process.env.SIGNUP_URL ?? "https://mizan-erp-chi.vercel.app/signup",
  /** Sales WhatsApp number in international form; anything that is not a digit is ignored. */
  whatsappNumber: process.env.WHATSAPP_NUMBER ?? "966565950609",
};

export type Links = { signup: string; whatsapp: string };

export function links(x: Extra): Links {
  const number = site.whatsappNumber.replace(/\D/g, "");
  return {
    signup: site.signupUrl,
    whatsapp: `https://wa.me/${number}?text=${encodeURIComponent(x.waText)}`,
  };
}
