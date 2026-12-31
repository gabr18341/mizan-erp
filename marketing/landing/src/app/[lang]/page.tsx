import { notFound } from "next/navigation";
import { getDictionary, hasLocale } from "@/i18n/dictionaries";
import { links } from "@/lib/site";
import { PageChrome } from "@/components/page-chrome";
import { Nav } from "@/components/nav";
import { Hero } from "@/components/hero";
import { Marquee } from "@/components/marquee";
import { Statement } from "@/components/statement";
import { Modules } from "@/components/modules";
import { Offline } from "@/components/offline";
import { Rate } from "@/components/rate";
import { WhatsApp } from "@/components/whatsapp";
import { People } from "@/components/people";
import { Pricing } from "@/components/pricing";
import { Survey } from "@/components/survey";
import { CourseBand } from "@/components/course-sections";
import { Faq } from "@/components/faq";
import { StructuredData } from "@/components/structured-data";
import { Final } from "@/components/final";
import { LandingEffects, type EffectStrings } from "@/components/landing-effects";

export default async function Page({ params }: PageProps<"/[lang]">) {
  const { lang } = await params;
  if (!hasLocale(lang)) notFound();
  const dict = getDictionary(lang);
  const { t, x } = dict;
  const props = { ...dict, links: links(x) };
  const effectStrings: EffectStrings = {
    online: t.online,
    offline: t.offline,
    synced: t.synced,
    pending: t.pending,
    uploaded: t.uploaded,
    billedY: t.billedY,
    debit: x.debit,
    credit: x.credit,
  };

  return (
    <>
      <StructuredData {...dict} />
      <a className="skip" href="#top">{x.skipLabel}</a>
      <PageChrome />
      <Nav {...props} />
      <main id="top" tabIndex={-1}>
        <Hero {...props} />
        <Marquee {...props} />
        <Statement {...props} />
        <Modules {...props} />
        <Offline {...props} />
        <Rate {...props} />
        <WhatsApp {...props} />
        <People {...props} />
        <Pricing {...props} />
        <Survey {...props} />
        <CourseBand lang={lang} />
        <Faq {...props} />
        <Final {...props} />
      </main>
      <LandingEffects s={effectStrings} />
    </>
  );
}
