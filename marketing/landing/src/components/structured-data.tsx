import { aboutPath, localePath, tourPath, type Dictionary } from "@/i18n/dictionaries";
import { org, plans, site, social } from "@/lib/site";
import { shots } from "./screens";

/** FAQ entries shown on the page, in order; the JSON-LD repeats them word for word. */
export const faqKeys = [1, 2, 3, 4, 5, 6, 7, 8] as const;

/** Who makes Mizan, as one Organization node; the home page and About both carry it under the same @id. */
export function organizationLd({ lang, t }: Pick<Dictionary, "lang" | "t">) {
  const base = site.url.replace(/\/$/, "");
  const abs = (path: string) => new URL(path, base + "/").toString();
  const sameAs = social.map((s) => s.url);
  return {
    "@type": "Organization",
    "@id": `${base}/#organization`,
    name: "Mizan ERP",
    alternateName: org.alternateNames,
    ...(org.legalName && { legalName: org.legalName }),
    url: base + "/",
    logo: { "@type": "ImageObject", url: abs("/logo.png"), width: 512, height: 512 },
    image: abs(`/og-${lang}.png`),
    description: t.aboutP,
    foundingDate: org.foundingDate,
    areaServed: { "@type": "Country", name: "Sudan", identifier: "SD" },
    knowsLanguage: ["ar", "en"],
    ...(sameAs.length > 0 && { sameAs }),
    contactPoint: {
      "@type": "ContactPoint",
      contactType: "sales",
      url: `https://wa.me/${site.whatsappNumber.replace(/\D/g, "")}`,
      ...(org.email && { email: org.email }),
      availableLanguage: ["Arabic", "English"],
      areaServed: "SD",
    },
  };
}

/**
 * Schema.org JSON-LD for search engines and AI assistants: who makes Mizan (Organization), the site,
 * this page, the product with its plans (SoftwareApplication) and the FAQ. Every fact here is also
 * visible on the page; nothing is said only to machines.
 */
export function StructuredData({ lang, t, x }: Dictionary) {
  const base = site.url.replace(/\/$/, "");
  const abs = (path: string) => new URL(path, base + "/").toString();
  const pageUrl = abs(localePath(lang));
  const orgId = `${base}/#organization`;
  const siteId = `${base}/#website`;
  const appId = `${base}/#software`;
  const organization = { ...organizationLd({ lang, t }), subjectOf: { "@id": `${abs(aboutPath(lang))}#webpage` } };

  const website = {
    "@type": "WebSite",
    "@id": siteId,
    url: base + "/",
    name: "Mizan ERP",
    alternateName: org.alternateNames,
    inLanguage: ["ar", "en"],
    publisher: { "@id": orgId },
  };

  const software = {
    "@type": "SoftwareApplication",
    "@id": appId,
    name: "Mizan ERP",
    alternateName: org.alternateNames,
    url: base + "/",
    description: t.aboutP,
    applicationCategory: "BusinessApplication",
    applicationSubCategory: "ERP",
    operatingSystem: "Web browser",
    inLanguage: ["ar", "en"],
    image: abs(`/og-${lang}.png`),
    featureList: [t.m1h, t.m2h, t.m3h, t.m4h, t.m5h, t.m6h].join(", "),
    publisher: { "@id": orgId },
    screenshot: shots.map((s) => ({
      "@type": "ImageObject",
      url: abs(s.src),
      width: s.w,
      height: s.h,
      caption: t[`${s.key}a` as keyof typeof t],
    })),
    subjectOf: { "@id": `${abs(tourPath(lang))}#video` },
    offers: plans.map((p) => ({
      "@type": "Offer",
      name: t[p.key],
      price: p.monthly,
      priceCurrency: "USD",
      priceSpecification: {
        "@type": "UnitPriceSpecification",
        price: p.monthly,
        priceCurrency: "USD",
        unitCode: "MON",
        referenceQuantity: { "@type": "QuantitativeValue", value: 1, unitCode: "MON" },
      },
      eligibleRegion: { "@type": "Country", name: "Sudan" },
      url: site.signupUrl,
      availability: "https://schema.org/InStock",
    })),
  };

  const webpage = {
    "@type": "WebPage",
    "@id": `${pageUrl}#webpage`,
    url: pageUrl,
    name: x.metaTitle,
    description: x.metaDescription,
    inLanguage: lang,
    isPartOf: { "@id": siteId },
    about: { "@id": appId },
    mainEntity: { "@id": appId },
    publisher: { "@id": orgId },
    dateModified: org.updated,
    primaryImageOfPage: { "@type": "ImageObject", url: abs(`/og-${lang}.png`), width: 1200, height: 630 },
  };

  const faq = {
    "@type": "FAQPage",
    "@id": `${pageUrl}#faq`,
    inLanguage: lang,
    isPartOf: { "@id": `${pageUrl}#webpage` },
    mainEntity: faqKeys.map((n) => ({
      "@type": "Question",
      name: t[`q${n}`],
      acceptedAnswer: { "@type": "Answer", text: t[`a${n}`] },
    })),
  };

  const data = { "@context": "https://schema.org", "@graph": [organization, website, webpage, software, faq] };
  // "<" is escaped so no string in the data can close the script element.
  const json = JSON.stringify(data).replace(/</g, "\\u003c");
  return <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: json }} />;
}
