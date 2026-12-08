import type { Dictionary } from "@/i18n/dictionaries";
import type { getAbout } from "@/i18n/about";
import { org, type Links } from "@/lib/site";
import { SocialLinks } from "./social-icons";
import { Icon, LedgerHub, ScaleArt, type IconName } from "./about-art";

type AboutProps = Dictionary & { links: Links; ab: ReturnType<typeof getAbout> };

/** First screen: who we are in one line, the two actions, and the balance settling level. */
export function AboutHero({ t, ab, links }: AboutProps) {
  return (
    <section className="a-hero" aria-labelledby="h1">
      <div className="wrap">
        <div className="a-hero-copy">
          <p className="kicker" data-enter>{ab.kicker}</p>
          <h1 id="h1" className="split">{ab.h1}</h1>
          <p className="lead" data-enter>{ab.lead}</p>
          <div className="ctas" data-enter>
            <a className="btn lg gold magnetic" href={links.signup}><svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg><span className="lbl">{t.cta1}</span></a>
            <a className="btn lg ghost magnetic" href={links.whatsapp} target="_blank" rel="noopener"><svg aria-hidden="true"><use href="#i-wa" /></svg><span className="lbl">{ab.talk}</span></a>
          </div>
        </div>
        <div className="a-hero-art" data-hero-art>
          <ScaleArt label={ab.artLabel} />
        </div>
      </div>
    </section>
  );
}

/** The definition, in a paragraph an answer engine can quote whole, beside the one-ledger diagram. */
export function AboutWhat({ t, ab }: AboutProps) {
  const nodes: { name: IconName; label: string }[] = [
    { name: "pos", label: ab.m1 },
    { name: "sales", label: ab.m2 },
    { name: "stock", label: ab.m3 },
    { name: "buy", label: ab.m4 },
    { name: "ledger", label: ab.m5 },
    { name: "payroll", label: ab.m6 },
  ];
  return (
    <section className="a-what" id="what" tabIndex={-1} aria-labelledby="whath">
      <div className="wrap">
        <div className="a-what-copy">
          <h2 id="whath" className="split">{ab.whatH}</h2>
          <p className="a-def">{t.aboutP}</p>
        </div>
        <LedgerHub nodes={nodes} center={ab.hubCenter} label={ab.hubLabel} />
      </div>
    </section>
  );
}

/** The moment: five problems struck through one by one as their answers arrive (pinned on wide screens). */
export function AboutWhy({ ab }: AboutProps) {
  const rows: { icon: IconName; p: string; a: string }[] = [
    { icon: "offline", p: ab.w1p, a: ab.w1a },
    { icon: "rate", p: ab.w2p, a: ab.w2a },
    { icon: "bankak", p: ab.w3p, a: ab.w3a },
    { icon: "debts", p: ab.w4p, a: ab.w4a },
    { icon: "apps", p: ab.w5p, a: ab.w5a },
  ];
  return (
    <section className="a-why" id="why" tabIndex={-1} aria-labelledby="whyh">
      <div className="a-why-pin">
        <div className="wrap">
          <div className="a-why-head">
            <h2 id="whyh" className="split">{ab.whyH}</h2>
            <p className="lead">{ab.whyP}</p>
          </div>
          <ol className="a-rows" aria-label={ab.whyLabel}>
            {rows.map((r, i) => (
              <li key={r.icon} className="a-row">
                <span className="a-row-n" aria-hidden="true">{String(i + 1).padStart(2, "0")}</span>
                <Icon name={r.icon} className="a-row-ic" />
                <p className="a-prob"><span className="sr">{ab.probLbl}: </span><span className="a-strike">{r.p}</span></p>
                <svg className="a-row-arrow flip" aria-hidden="true"><use href="#i-arrow" /></svg>
                <p className="a-ans"><span className="sr">{ab.ansLbl}: </span>{r.a}</p>
              </li>
            ))}
          </ol>
        </div>
      </div>
    </section>
  );
}

/** How we work: four commitments, each with its icon. */
export function AboutHow({ ab }: AboutProps) {
  const cards: { icon: IconName; h: string; p: string }[] = [
    { icon: "merchants", h: ab.h1t, p: ab.h1p },
    { icon: "shield", h: ab.h2t, p: ab.h2p },
    { icon: "arabic", h: ab.h3t, p: ab.h3p },
    { icon: "price", h: ab.h4t, p: ab.h4p },
  ];
  return (
    <section className="a-how" id="how" tabIndex={-1} aria-labelledby="howh">
      <div className="wrap">
        <h2 id="howh" className="split">{ab.howH}</h2>
        <p className="lead">{ab.howP}</p>
        <ul className="a-cards">
          {cards.map((c) => (
            <li key={c.icon} className="a-card">
              <Icon name={c.icon} className={`a-card-ic ic-${c.icon}`} />
              <h3>{c.h}</h3>
              <p>{c.p}</p>
            </li>
          ))}
        </ul>
      </div>
    </section>
  );
}

/** The key facts as a list (with the date they were checked) and the ways to reach the team. */
export function AboutFacts({ lang, t, ab, links }: AboutProps) {
  const facts: [IconName, string, string][] = [
    ["cloud", t.fType, t.fTypeV],
    ["store", t.fFor, t.fForV],
    ["modules", t.fMods, t.fModsV],
    ["arabic", t.fLang, t.fLangV],
    ["price", t.fPrice, t.fPriceV],
    ["bankak", t.fPay, t.fPayV],
    ["devices", t.fUse, t.fUseV],
  ];
  const updated = new Intl.DateTimeFormat(lang === "ar" ? "ar-SD-u-nu-latn" : "en-GB", { dateStyle: "long", timeZone: "UTC" }).format(new Date(org.updated));
  return (
    <section className="a-facts" id="facts" tabIndex={-1} aria-labelledby="facth">
      <div className="wrap">
        <div>
          <h2 id="facth" className="split">{t.factsLabel}</h2>
          <dl className="a-dl">
            {facts.map(([icon, k, v]) => (
              <div key={k}>
                <Icon name={icon} />
                <dt>{k}</dt>
                <dd>{v}</dd>
              </div>
            ))}
          </dl>
          <p className="a-date">{t.updatedLbl}: <time dateTime={org.updated}>{updated}</time></p>
        </div>
        <aside className="a-contact" aria-labelledby="conth">
          <svg className="a-contact-mark" viewBox="0 0 368 196" aria-hidden="true"><use href="#i-mark" /></svg>
          <h3 id="conth">{ab.contactH}</h3>
          <p>{ab.contactP}</p>
          <a className="btn lg gold magnetic" href={links.whatsapp} target="_blank" rel="noopener"><svg aria-hidden="true"><use href="#i-wa" /></svg><span className="lbl">{ab.talk}</span></a>
          {org.email && <p className="a-mail">{ab.mailLbl}: <a href={`mailto:${org.email}`}>{org.email}</a></p>}
          <SocialLinks label={t.followLbl} className="soc a-social" />
        </aside>
      </div>
    </section>
  );
}
