import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { getDictionary, hasLocale, localePath, tourPath } from "@/i18n/dictionaries";
import { getTour } from "@/i18n/tour";
import { links, org, site } from "@/lib/site";
import { PageChrome } from "@/components/page-chrome";
import { Nav } from "@/components/nav";
import { Final } from "@/components/final";
import { demoVideo, shots } from "@/components/screens";
import { TourHero, TourOwner, TourPos, TourSales, TourStock, TourVideo } from "@/components/tour-sections";
import { SubpageEffects } from "@/components/subpage-effects";

export async function generateMetadata({ params }: PageProps<"/[lang]/tour">): Promise<Metadata> {
  const { lang } = await params;
  if (!hasLocale(lang)) return {};
  const tt = getTour(lang);
  return {
    title: tt.metaTitle,
    description: tt.metaDescription,
    alternates: {
      canonical: tourPath(lang),
      languages: { ar: tourPath("ar"), en: tourPath("en"), "x-default": tourPath("ar") },
    },
    openGraph: {
      type: "website",
      title: tt.metaTitle,
      description: tt.metaDescription,
      url: tourPath(lang),
      images: [{ url: "/screens/dashboard.webp", width: 1600, height: 1000, alt: getDictionary(lang).t.s1a }],
    },
    twitter: { card: "summary_large_image", title: tt.metaTitle, description: tt.metaDescription, images: ["/screens/dashboard.webp"] },
  };
}

/** JSON-LD of the tour: the page, its place under the home page, the demo video and the screenshots. */
function TourData({ lang }: { lang: "ar" | "en" }) {
  const { t } = getDictionary(lang);
  const tt = getTour(lang);
  const base = site.url.replace(/\/$/, "");
  const abs = (p: string) => new URL(p, base + "/").toString();
  const url = abs(tourPath(lang));
  const data = {
    "@context": "https://schema.org",
    "@graph": [
      {
        "@type": "WebPage",
        "@id": `${url}#webpage`,
        url,
        name: tt.metaTitle,
        description: tt.metaDescription,
        inLanguage: lang,
        isPartOf: { "@id": `${base}/#website` },
        about: { "@id": `${base}/#software` },
        dateModified: org.updated,
        breadcrumb: { "@id": `${url}#breadcrumb` },
        primaryImageOfPage: { "@type": "ImageObject", url: abs("/screens/dashboard.webp"), width: 1600, height: 1000 },
        image: shots.map((s) => ({ "@type": "ImageObject", url: abs(s.src), width: s.w, height: s.h, caption: t[`${s.key}a`] })),
        video: { "@id": `${url}#video` },
      },
      {
        "@type": "BreadcrumbList",
        "@id": `${url}#breadcrumb`,
        itemListElement: [
          { "@type": "ListItem", position: 1, name: lang === "ar" ? "ميزان" : "Mizan ERP", item: abs(localePath(lang)) },
          { "@type": "ListItem", position: 2, name: tt.crumb, item: url },
        ],
      },
      {
        "@type": "VideoObject",
        "@id": `${url}#video`,
        name: t.vidT,
        description: t.vidP,
        thumbnailUrl: abs(demoVideo.poster),
        contentUrl: abs(demoVideo.src),
        uploadDate: `${org.updated}T00:00:00Z`,
        duration: `PT${demoVideo.seconds}S`,
        inLanguage: "ar",
        publisher: { "@id": `${base}/#organization` },
        about: { "@id": `${base}/#software` },
      },
    ],
  };
  return <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(data).replace(/</g, "\\u003c") }} />;
}

export default async function TourPage({ params }: PageProps<"/[lang]/tour">) {
  const { lang } = await params;
  if (!hasLocale(lang)) notFound();
  const dict = getDictionary(lang);
  const tt = getTour(lang);
  const props = { ...dict, links: links(dict.x), page: "tour" as const };
  const tour = { ...props, tt };
  return (
    <>
      <TourData lang={lang} />
      <a className="skip" href="#top">{dict.x.skipLabel}</a>
      <PageChrome />
      <Nav {...props} />
      <main id="top" tabIndex={-1} className="tour">
        <TourHero {...tour} />
        <TourPos {...tour} />
        <TourVideo {...tour} />
        <TourOwner {...tour} />
        <TourSales {...tour} />
        <TourStock {...tour} />
        <Final {...props} />
      </main>
      <SubpageEffects page="tour" />
    </>
  );
}
