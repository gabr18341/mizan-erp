import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { aboutPath, getDictionary, hasLocale, localePath } from "@/i18n/dictionaries";
import { getAbout } from "@/i18n/about";
import { links, org, site } from "@/lib/site";
import { PageChrome } from "@/components/page-chrome";
import { Nav } from "@/components/nav";
import { Final } from "@/components/final";
import { AboutFacts, AboutHero, AboutHow, AboutWhat, AboutWhy } from "@/components/about-sections";
import { SubpageEffects } from "@/components/subpage-effects";
import { organizationLd } from "@/components/structured-data";

export async function generateMetadata({ params }: PageProps<"/[lang]/about">): Promise<Metadata> {
  const { lang } = await params;
  if (!hasLocale(lang)) return {};
  const ab = getAbout(lang);
  const og = lang === "ar" ? "/og-ar.png" : "/og-en.png";
  return {
    title: ab.metaTitle,
    description: ab.metaDescription,
    alternates: {
      canonical: aboutPath(lang),
      languages: { ar: aboutPath("ar"), en: aboutPath("en"), "x-default": aboutPath("ar") },
    },
    openGraph: { type: "website", title: ab.metaTitle, description: ab.metaDescription, url: aboutPath(lang), images: [og] },
    twitter: { card: "summary_large_image", title: ab.metaTitle, description: ab.metaDescription, images: [og] },
  };
}

/** JSON-LD of About: an AboutPage about the organization, with its place under the home page. */
function AboutData({ lang }: { lang: "ar" | "en" }) {
  const { t } = getDictionary(lang);
  const ab = getAbout(lang);
  const base = site.url.replace(/\/$/, "");
  const abs = (p: string) => new URL(p, base + "/").toString();
  const url = abs(aboutPath(lang));
  const data = {
    "@context": "https://schema.org",
    "@graph": [
      {
        "@type": "AboutPage",
        "@id": `${url}#webpage`,
        url,
        name: ab.metaTitle,
        description: ab.metaDescription,
        inLanguage: lang,
        isPartOf: { "@id": `${base}/#website` },
        about: { "@id": `${base}/#organization` },
        mainEntity: { "@id": `${base}/#organization` },
        mentions: { "@id": `${base}/#software` },
        abstract: t.aboutP,
        dateModified: org.updated,
        breadcrumb: { "@id": `${url}#breadcrumb` },
      },
      organizationLd({ lang, t }),
      {
        "@type": "BreadcrumbList",
        "@id": `${url}#breadcrumb`,
        itemListElement: [
          { "@type": "ListItem", position: 1, name: lang === "ar" ? "ميزان" : "Mizan ERP", item: abs(localePath(lang)) },
          { "@type": "ListItem", position: 2, name: ab.crumb, item: url },
        ],
      },
    ],
  };
  return <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(data).replace(/</g, "\\u003c") }} />;
}

export default async function AboutPage({ params }: PageProps<"/[lang]/about">) {
  const { lang } = await params;
  if (!hasLocale(lang)) notFound();
  const dict = getDictionary(lang);
  const props = { ...dict, links: links(dict.x), page: "about" as const };
  const about = { ...props, ab: getAbout(lang) };
  return (
    <>
      <AboutData lang={lang} />
      <a className="skip" href="#top">{dict.x.skipLabel}</a>
      <PageChrome />
      <Nav {...props} />
      <main id="top" tabIndex={-1} className="about-page">
        <AboutHero {...about} />
        <AboutWhat {...about} />
        <AboutWhy {...about} />
        <AboutHow {...about} />
        <AboutFacts {...about} />
        <Final {...props} />
      </main>
      <SubpageEffects page="about" />
    </>
  );
}
