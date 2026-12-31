import type { MetadataRoute } from "next";
import { aboutPath, contactPath, coursePath, localePath, locales, tourPath, type Locale } from "@/i18n/dictionaries";
import { org, site } from "@/lib/site";

export default function sitemap(): MetadataRoute.Sitemap {
  const url = (path: string) => new URL(path, site.url).toString();
  const pages: { path: (l: Locale) => string; priority: number }[] = [
    { path: localePath, priority: 1 },
    { path: tourPath, priority: 0.8 },
    { path: coursePath, priority: 0.8 },
    { path: aboutPath, priority: 0.7 },
    { path: contactPath, priority: 0.6 },
  ];
  return pages.flatMap(({ path, priority }) => {
    const languages = Object.fromEntries(locales.map((l) => [l, url(path(l))]));
    return locales.map((lang) => ({
      url: url(path(lang)),
      lastModified: org.updated,
      changeFrequency: "weekly" as const,
      priority: lang === "ar" ? priority : priority - 0.1,
      alternates: { languages },
      ...(path === tourPath && { images: ["/screens/dashboard.webp", "/screens/pos.webp", "/screens/pos-offline.webp"].map(url) }),
    }));
  });
}
