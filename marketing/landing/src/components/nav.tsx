import { locales, localePath } from "@/i18n/dictionaries";
import type { SectionProps } from "./types";

export function Nav({ lang, t, x, links }: SectionProps) {
  const other = locales.find((l) => l !== lang)!;
  return (
    <header className="nav" id="nav">
      <div className="wrap">
        <a className="brand" href="#top" aria-label={t.brand}><svg className="logo" viewBox="0 0 932 539" aria-hidden="true"><use href="#i-logo" /></svg></a>
        <ul>
          <li><a href="#features">{t.nav1}</a></li>
          <li><a href="#offline">{t.nav2}</a></li>
          <li><a href="#pricing">{t.nav3}</a></li>
          <li><a href="#faq">{t.nav4}</a></li>
        </ul>
        {/* A plain link on purpose: a full load gives the other language a fresh page for its animations. */}
        <a className="lang" id="lang" href={localePath(other)} hrefLang={other} lang={other} aria-label={`${x.switchLabel} – ${x.switchAria}`}>{x.switchLabel}</a>
        <a className="btn magnetic" href={links.signup}><span className="lbl"><span>{t.navCta}</span></span></a>
      </div>
    </header>
  );
}
