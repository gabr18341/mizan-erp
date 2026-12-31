import { aboutPath, contactPath, coursePath, locales, localePath, pagePath, tourPath } from "@/i18n/dictionaries";
import { getTour } from "@/i18n/tour";
import { getAbout } from "@/i18n/about";
import { getContact } from "@/i18n/contact";
import { getCourse } from "@/i18n/course";
import { MobileMenu } from "./mobile-menu";
import type { SectionProps } from "./types";

export function Nav({ lang, t, x, links, page = "home" }: SectionProps) {
  const other = locales.find((l) => l !== lang)!;
  const home = page === "home" ? "" : localePath(lang);
  const brandHref = page === "home" ? "#top" : localePath(lang);
  const items = [
    { href: `${home}#features`, label: t.nav1 },
    { href: tourPath(lang), label: getTour(lang).navLabel, current: page === "tour" },
    { href: `${home}#pricing`, label: t.nav3 },
    { href: coursePath(lang), label: getCourse(lang).navLabel, current: page === "course" },
    { href: aboutPath(lang), label: getAbout(lang).navLabel, current: page === "about" },
    { href: `${home}#faq`, label: t.nav4 },
    { href: contactPath(lang), label: getContact(lang).navLabel, current: page === "contact" },
  ];
  const switchHref = pagePath(page, other);
  const switchAria = `${x.switchLabel} – ${x.switchAria}`;
  return (
    <header className="nav" id="nav">
      <div className="wrap">
        <a className="brand" href={brandHref} aria-label={t.brand}><svg className="logo" viewBox="0 0 932 539" aria-hidden="true"><use href="#i-logo" /></svg></a>
        <ul>
          {items.map((it) => (
            <li key={it.href}><a href={it.href} aria-current={it.current ? "page" : undefined}>{it.label}</a></li>
          ))}
        </ul>
        {/* A plain link on purpose: a full load gives the other language a fresh page for its animations. */}
        <a className="lang" id="lang" href={switchHref} hrefLang={other} lang={other} aria-label={switchAria}>{x.switchLabel}</a>
        <a className="btn magnetic" href={links.signup}><span className="lbl"><span>{t.navCta}</span></span></a>
        <MobileMenu
          items={items}
          brandHref={brandHref}
          brandLabel={t.brand}
          signup={{ href: links.signup, label: t.cta1 }}
          whatsapp={{ href: links.whatsapp, label: t.cta2 }}
          other={{ href: switchHref, label: x.switchLabel, lang: other, aria: switchAria }}
          labels={{ open: t.menuOpen, close: t.menuClose, menu: t.menuLbl, follow: t.followLbl }}
        />
      </div>
    </header>
  );
}
