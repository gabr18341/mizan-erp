import type { MetadataRoute } from "next";
import { localePath, locales } from "@/i18n/dictionaries";
import { site } from "@/lib/site";

export default function sitemap(): MetadataRoute.Sitemap {
  const url = (path: string) => new URL(path, site.url).toString();
  const languages = Object.fromEntries(locales.map((l) => [l, url(localePath(l))]));
  return locales.map((lang) => ({ url: url(localePath(lang)), alternates: { languages } }));
}
