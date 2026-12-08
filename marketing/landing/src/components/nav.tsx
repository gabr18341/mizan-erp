import { aboutPath, locales, localePath, pagePath, tourPath } from "@/i18n/dictionaries";
import { getTour } from "@/i18n/tour";
import { getAbout } from "@/i18n/about";
import type { SectionProps } from "./types";

export function Nav({ lang, t, x, links, page = "home" }: SectionProps) {
  const other = locales.find((l) => l !== lang)!;
  const home = page === "home" ? "" : localePath(lang);
  return (
    <header className="nav" id="nav">
      <div className="wrap">
        <a className="brand" href={page === "home" ? "#top" : localePath(lang)} aria-label={t.brand}><svg className="logo" viewBox="0 0 932 539" aria-hidden="true"><use href="#i-logo" /></svg></a>
        <ul>
          <li><a href={`${home}#features`}>{t.nav1}</a></li>
          <li><a href={tourPath(lang)} aria-current={page === "tour" ? "page" : undefined}>{getTour(lang).navLabel}</a></li>
          <li><a href={`${home}#pricing`}>{t.nav3}</a></li>
          <li><a href={aboutPath(lang)} aria-current={page === "about" ? "page" : undefined}>{getAbout(lang).navLabel}</a></li>
          <li><a href={`${home}#faq`}>{t.nav4}</a></li>
        </ul>
        {/* A plain link on purpose: a full load gives the other language a fresh page for its animations. */}
        <a className="lang" id="lang" href={pagePath(page, other)} hrefLang={other} lang={other} aria-label={`${x.switchLabel} – ${x.switchAria}`}>{x.switchLabel}</a>
        <a className="btn magnetic" href={links.signup}><span className="lbl"><span>{t.navCta}</span></span></a>
      </div>
    </header>
  );
}
