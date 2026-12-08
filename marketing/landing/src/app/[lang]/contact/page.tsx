import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { contactPath, getDictionary, hasLocale, localePath } from "@/i18n/dictionaries";
import { getContact } from "@/i18n/contact";
import { links, org, site } from "@/lib/site";
import { PageChrome } from "@/components/page-chrome";
import { Nav } from "@/components/nav";
import { Final } from "@/components/final";
import { ContactHero, ContactNext, ContactWays, ContactWrite } from "@/components/contact-sections";
import { SubpageEffects } from "@/components/subpage-effects";
import { organizationLd } from "@/components/structured-data";

export async function generateMetadata({ params }: PageProps<"/[lang]/contact">): Promise<Metadata> {
  const { lang } = await params;
  if (!hasLocale(lang)) return {};
  const c = getContact(lang);
  const og = lang === "ar" ? "/og-ar.png" : "/og-en.png";
  return {
    title: c.metaTitle,
    description: c.metaDescription,
    alternates: {
      canonical: contactPath(lang),
      languages: { ar: contactPath("ar"), en: contactPath("en"), "x-default": contactPath("ar") },
    },
    openGraph: { type: "website", title: c.metaTitle, description: c.metaDescription, url: contactPath(lang), images: [og] },
    twitter: { card: "summary_large_image", title: c.metaTitle, description: c.metaDescription, images: [og] },
  };
}

/** JSON-LD of Contact: a ContactPage about the organization (which carries the contact point), under the home page. */
function ContactData({ lang }: { lang: "ar" | "en" }) {
  const { t } = getDictionary(lang);
  const c = getContact(lang);
  const base = site.url.replace(/\/$/, "");
  const abs = (p: string) => new URL(p, base + "/").toString();
  const url = abs(contactPath(lang));
  const data = {
    "@context": "https://schema.org",
    "@graph": [
      {
        "@type": "ContactPage",
        "@id": `${url}#webpage`,
        url,
        name: c.metaTitle,
        description: c.metaDescription,
        inLanguage: lang,
        isPartOf: { "@id": `${base}/#website` },
        about: { "@id": `${base}/#organization` },
        mainEntity: { "@id": `${base}/#organization` },
        dateModified: org.updated,
        breadcrumb: { "@id": `${url}#breadcrumb` },
      },
      organizationLd({ lang, t }),
      {
        "@type": "BreadcrumbList",
        "@id": `${url}#breadcrumb`,
        itemListElement: [
          { "@type": "ListItem", position: 1, name: lang === "ar" ? "ميزان" : "Mizan ERP", item: abs(localePath(lang)) },
          { "@type": "ListItem", position: 2, name: c.crumb, item: url },
        ],
      },
    ],
  };
  return <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(data).replace(/</g, "\\u003c") }} />;
}

export default async function ContactPage({ params }: PageProps<"/[lang]/contact">) {
  const { lang } = await params;
  if (!hasLocale(lang)) notFound();
  const dict = getDictionary(lang);
  const props = { ...dict, links: links(dict.x), page: "contact" as const };
  const contact = { ...props, c: getContact(lang) };
  return (
    <>
      <ContactData lang={lang} />
      <a className="skip" href="#top">{dict.x.skipLabel}</a>
      <PageChrome />
      <Nav {...props} />
      <main id="top" tabIndex={-1} className="contact-page">
        <ContactHero {...contact} />
        <ContactWrite {...contact} />
        <ContactWays {...contact} />
        <ContactNext {...contact} />
        <Final {...props} />
      </main>
      <SubpageEffects page="contact" />
    </>
  );
}
