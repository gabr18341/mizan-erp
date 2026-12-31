import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { coursePath, getDictionary, hasLocale, localePath } from "@/i18n/dictionaries";
import { getCourse } from "@/i18n/course";
import { links, site } from "@/lib/site";
import { PageChrome } from "@/components/page-chrome";
import { Nav } from "@/components/nav";
import { Final } from "@/components/final";
import { CourseHero, CourseLearn, CourseRegister, CourseSteps } from "@/components/course-sections";
import { SubpageEffects } from "@/components/subpage-effects";
import { organizationLd } from "@/components/structured-data";

export async function generateMetadata({ params }: PageProps<"/[lang]/course">): Promise<Metadata> {
  const { lang } = await params;
  if (!hasLocale(lang)) return {};
  const c = getCourse(lang);
  const og = lang === "ar" ? "/og-ar.png" : "/og-en.png";
  return {
    title: c.metaTitle,
    description: c.metaDescription,
    alternates: {
      canonical: coursePath(lang),
      languages: { ar: coursePath("ar"), en: coursePath("en"), "x-default": coursePath("ar") },
    },
    openGraph: { type: "website", title: c.metaTitle, description: c.metaDescription, url: coursePath(lang), images: [og] },
    twitter: { card: "summary_large_image", title: c.metaTitle, description: c.metaDescription, images: [og] },
  };
}

/** JSON-LD of the course: a Course by the organization, free to attend. Its dates are left out until they exist. */
function CourseData({ lang }: { lang: "ar" | "en" }) {
  const { t } = getDictionary(lang);
  const c = getCourse(lang);
  const base = site.url.replace(/\/$/, "");
  const abs = (p: string) => new URL(p, base + "/").toString();
  const url = abs(coursePath(lang));
  const data = {
    "@context": "https://schema.org",
    "@graph": [
      {
        "@type": "Course",
        "@id": `${url}#course`,
        url,
        name: c.crumb,
        description: c.lead,
        inLanguage: lang,
        isAccessibleForFree: true,
        audience: { "@type": "EducationalAudience", educationalRole: "student", audienceType: c.kicker },
        provider: { "@id": `${base}/#organization` },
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

export default async function CoursePage({ params }: PageProps<"/[lang]/course">) {
  const { lang } = await params;
  if (!hasLocale(lang)) notFound();
  const dict = getDictionary(lang);
  const props = { ...dict, links: links(dict.x), page: "course" as const };
  const course = { ...props, c: getCourse(lang) };
  return (
    <>
      <CourseData lang={lang} />
      <a className="skip" href="#top">{dict.x.skipLabel}</a>
      <PageChrome />
      <Nav {...props} />
      <main id="top" tabIndex={-1} className="course-page">
        <CourseHero {...course} />
        <CourseLearn {...course} />
        <CourseSteps {...course} />
        <CourseRegister {...course} />
        <Final {...props} />
      </main>
      <SubpageEffects page="course" />
    </>
  );
}
