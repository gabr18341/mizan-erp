import { aboutPath, contactPath, coursePath, localePath, tourPath } from "@/i18n/dictionaries";
import { getContact } from "@/i18n/contact";
import { getCourse } from "@/i18n/course";
import { getAbout } from "@/i18n/about";
import { getTour } from "@/i18n/tour";
import { org } from "@/lib/site";
import { SocialLinks } from "./social-icons";
import type { SectionProps } from "./types";

export function Final({ lang, t, links, page = "home" }: SectionProps) {
  const home = page === "home" ? "" : localePath(lang);
  return (
    <section className="final" id="start" tabIndex={-1} aria-labelledby="endh">
      <div className="wrap">
        <svg className="mark" viewBox="0 0 368 196" aria-hidden="true" style={{ color: "#EADCC8" }}><use href="#i-mark" /></svg>
        <h2 id="endh" className="split">{t.endH}</h2>
        <p className="lead">{t.endLead}</p>
        <div className="ctas">
          <a className="btn lg gold magnetic" href={links.signup}><svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg><span className="lbl">{t.cta1}</span></a>
          <a className="btn lg ghost magnetic" href={links.whatsapp} target="_blank" rel="noopener"><svg aria-hidden="true"><use href="#i-wa" /></svg><span className="lbl">{t.cta2}</span></a>
        </div>
        <footer className="foot">
          <div className="foot-top">
            <svg className="foot-giant" viewBox="0 0 932 539" aria-hidden="true"><use href="#i-logo" /></svg>
            <div className="foot-brand">
              <a className="brand" href={page === "home" ? "#top" : localePath(lang)} aria-label={t.brand}><svg className="logo" viewBox="0 0 932 539" aria-hidden="true"><use href="#i-logo" /></svg></a>
              <p className="foot-tag">{t.h1}</p>
              <SocialLinks label={t.followLbl} className="soc" />
            </div>
            <nav className="foot-col" aria-labelledby="foot-p">
              <p className="foot-h" id="foot-p">{t.footProduct}</p>
              <ul>
                <li><a href={`${home}#features`}>{t.nav1}</a></li>
                <li><a href={tourPath(lang)}>{getTour(lang).navLabel}</a></li>
                <li><a href={`${home}#offline`}>{t.nav2}</a></li>
                <li><a href={`${home}#pricing`}>{t.nav3}</a></li>
              </ul>
            </nav>
            <nav className="foot-col" aria-labelledby="foot-c">
              <p className="foot-h" id="foot-c">{t.footCompany}</p>
              <ul>
                <li><a href={aboutPath(lang)}>{getAbout(lang).navLabel}</a></li>
                <li><a href={coursePath(lang)}>{getCourse(lang).navLabel}</a></li>
                <li><a href={`${home}#faq`}>{t.nav4}</a></li>
                {links.survey && <li><a href={`${home}#survey`}>{t.footSurvey}</a></li>}
                <li><a href={contactPath(lang)}>{getContact(lang).navLabel}</a></li>
              </ul>
            </nav>
            <div className="foot-col">
              <p className="foot-h" id="foot-t">{t.footContact}</p>
              <ul aria-labelledby="foot-t">
                <li><a href={links.whatsapp} target="_blank" rel="noopener"><svg aria-hidden="true"><use href="#i-wa" /></svg>{t.footWa}</a></li>
                {org.email && <li><a href={`mailto:${org.email}`}><svg aria-hidden="true" viewBox="0 0 24 24"><rect x="3" y="5.5" width="18" height="13" rx="1.5" fill="none" stroke="currentColor" strokeWidth="1.8" /><path d="M3.5 7l8.5 6.5L20.5 7" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round" /></svg><span dir="ltr">{org.email}</span></a></li>}
              </ul>
            </div>
          </div>
          <div className="foot-bottom">
            <span>{t.copy}</span>
            <a className="foot-up" href="#top">{t.footTop}<svg aria-hidden="true"><use href="#i-arrow" /></svg></a>
          </div>
        </footer>
      </div>
    </section>
  );
}
