import type { Metadata, Viewport } from "next";
import { notFound } from "next/navigation";
import { getDictionary, hasLocale, localePath, locales } from "@/i18n/dictionaries";
import { site } from "@/lib/site";
import { fab } from "@/i18n/fab";
import { WhatsAppFab } from "@/components/whatsapp-fab";
import { fontVariables } from "../fonts";
import "../globals.css";

export const dynamicParams = false;

export function generateStaticParams() {
  return locales.map((lang) => ({ lang }));
}

export const viewport: Viewport = { themeColor: "#0A0F14", colorScheme: "dark" };

export async function generateMetadata({ params }: LayoutProps<"/[lang]">): Promise<Metadata> {
  const { lang } = await params;
  if (!hasLocale(lang)) return {};
  const { x } = getDictionary(lang);
  return {
    metadataBase: new URL(site.url),
    title: x.metaTitle,
    description: x.metaDescription,
    applicationName: "Mizan ERP",
    keywords: x.keywords,
    category: "business software",
    authors: [{ name: lang === "ar" ? "ميزان" : "Mizan", url: site.url }],
    creator: "Mizan ERP",
    publisher: "Mizan ERP",
    formatDetection: { telephone: false },
    robots: { index: true, follow: true, googleBot: { index: true, follow: true, "max-image-preview": "large", "max-snippet": -1 } },
    alternates: {
      canonical: localePath(lang),
      languages: { ar: localePath("ar"), en: localePath("en"), "x-default": localePath("ar") },
    },
    openGraph: {
      type: "website",
      siteName: lang === "ar" ? "ميزان Mizan ERP" : "Mizan ERP",
      title: x.metaTitle,
      description: x.metaDescription,
      url: localePath(lang),
      locale: lang === "ar" ? "ar_SD" : "en_US",
      // Static images: the Arabic line is shaped offline (next/og does not join Arabic letters).
      images: [{ url: `/og-${lang}.png`, width: 1200, height: 630, alt: x.ogImageAlt }],
    },
    twitter: { card: "summary_large_image", title: x.metaTitle, description: x.metaDescription, images: [{ url: `/og-${lang}.png`, alt: x.ogImageAlt }] },
  };
}

/**
 * Runs before first paint: turns on JS-only styles and caps the intro loader at 3.5s, even if the page
 * script is slow or never arrives. The page script cancels the timer (window.__mzLoader) and runs the
 * loader itself when it starts in time.
 */
const bootScript =
  "document.documentElement.classList.add('js');" +
  "window.__mzLoader=setTimeout(function(){document.documentElement.classList.add('ld-done')},3500)";

export default async function RootLayout({ children, params }: LayoutProps<"/[lang]">) {
  const { lang } = await params;
  if (!hasLocale(lang)) notFound();
  const { x } = getDictionary(lang);
  return (
    <html lang={lang} dir={x.dir} className={fontVariables} suppressHydrationWarning>
      <head>
        <script dangerouslySetInnerHTML={{ __html: bootScript }} />
      </head>
      <body>
        {children}
        <WhatsAppFab s={fab[lang]} number={site.whatsappNumber.replace(/\D/g, "")} text={x.waText} />
      </body>
    </html>
  );
}
