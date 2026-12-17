import type { Metadata } from "next";
import localFont from "next/font/local";
import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { IntlProviders } from "@/components/IntlProviders";
import { IconSprite } from "@/components/ui/IconSprite";
import "./globals.css";

// Self-hosted fonts (TRD 05 section 4): no Google Fonts at runtime. next/font needs literal options,
// so the unicode ranges are repeated. Each family is split by subset so the browser downloads only
// the Arabic or Latin file it needs. Alexandria is a variable font so headings can use weight 450.
const alexandriaLatin = localFont({
  src: "./fonts/alexandria-latin-wght-normal.woff2",
  weight: "100 900",
  variable: "--f-alexandria-latin",
  declarations: [{ prop: "unicode-range", value: "U+0000-00FF, U+0131, U+0152-0153, U+02BB-02BC, U+02C6, U+02DA, U+02DC, U+2000-206F, U+2074, U+20AC, U+2122, U+2191, U+2193, U+2212, U+2215, U+FEFF, U+FFFD" }],
  display: "swap",
});
const alexandriaArabic = localFont({
  src: "./fonts/alexandria-arabic-wght-normal.woff2",
  weight: "100 900",
  variable: "--f-alexandria-arabic",
  declarations: [{ prop: "unicode-range", value: "U+0600-06FF, U+0750-077F, U+0870-088E, U+0890-0891, U+0898-08E1, U+08E3-08FF, U+200C-200E, U+2010-2011, U+204F, U+2E41, U+FB50-FDFF, U+FE70-FE74, U+FE76-FEFC" }],
  display: "swap",
});
const plexLatin = localFont({
  src: [
    { path: "./fonts/ibm-plex-sans-arabic-latin-400-normal.woff2", weight: "400", style: "normal" },
    { path: "./fonts/ibm-plex-sans-arabic-latin-500-normal.woff2", weight: "500", style: "normal" },
    { path: "./fonts/ibm-plex-sans-arabic-latin-600-normal.woff2", weight: "600", style: "normal" },
  ],
  variable: "--f-plex-latin",
  declarations: [{ prop: "unicode-range", value: "U+0000-00FF, U+0131, U+0152-0153, U+02BB-02BC, U+02C6, U+02DA, U+02DC, U+2000-206F, U+2074, U+20AC, U+2122, U+2191, U+2193, U+2212, U+2215, U+FEFF, U+FFFD" }],
  display: "swap",
});
const plexArabic = localFont({
  src: [
    { path: "./fonts/ibm-plex-sans-arabic-arabic-400-normal.woff2", weight: "400", style: "normal" },
    { path: "./fonts/ibm-plex-sans-arabic-arabic-500-normal.woff2", weight: "500", style: "normal" },
    { path: "./fonts/ibm-plex-sans-arabic-arabic-600-normal.woff2", weight: "600", style: "normal" },
  ],
  variable: "--f-plex-arabic",
  declarations: [{ prop: "unicode-range", value: "U+0600-06FF, U+0750-077F, U+0870-088E, U+0890-0891, U+0898-08E1, U+08E3-08FF, U+200C-200E, U+2010-2011, U+204F, U+2E41, U+FB50-FDFF, U+FE70-FE74, U+FE76-FEFC" }],
  display: "swap",
});
const plexMono = localFont({
  src: "./fonts/ibm-plex-mono-latin-500-normal.woff2",
  weight: "500",
  variable: "--f-plex-mono",
  declarations: [{ prop: "unicode-range", value: "U+0000-00FF, U+0131, U+0152-0153, U+02BB-02BC, U+02C6, U+02DA, U+02DC, U+2000-206F, U+2074, U+20AC, U+2122, U+2191, U+2193, U+2212, U+2215, U+FEFF, U+FFFD" }],
  display: "swap",
});

export async function generateMetadata(): Promise<Metadata> {
  const t = await getTranslations("meta");
  // The app is private: no indexing. The landing page (separate project) is the public face.
  return { title: t("title"), description: t("description"), robots: { index: false, follow: false } };
}

const fontVars = [alexandriaLatin, alexandriaArabic, plexLatin, plexArabic, plexMono]
  .map((f) => f.variable)
  .join(" ");

export default function RootLayout({ children }: LayoutProps<"/">) {
  // Arabic RTL is the default; IntlProviders flips lang/dir on the client when the visitor picks English.
  return (
    <html lang="ar" dir="rtl" className={fontVars}>
      <body>
        <IconSprite />
        {/* The locale cookie is a request-time read, so everything sits behind one boundary (Cache Components). */}
        <Suspense fallback={null}>
          <IntlProviders>{children}</IntlProviders>
        </Suspense>
      </body>
    </html>
  );
}
