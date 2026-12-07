import type { SectionProps } from "./types";

export function Final({ t, links }: SectionProps) {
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
          <a className="brand" href="#top" aria-label={t.brand}><svg className="logo" viewBox="0 0 932 539" aria-hidden="true"><use href="#i-logo" /></svg></a>
          <nav aria-label={t.footNav}><a href="#features">{t.nav1}</a><a href="#offline">{t.nav2}</a><a href="#pricing">{t.nav3}</a><a href="#faq">{t.nav4}</a></nav>
          <span>{t.copy}</span>
        </footer>
      </div>
    </section>
  );
}
