import { coursePath, type Dictionary, type Locale } from "@/i18n/dictionaries";
import { getCourse, type CourseStrings } from "@/i18n/course";
import { site, type Links } from "@/lib/site";
import { choices } from "@/lib/course";
import { Icon, type IconName } from "./about-art";
import { CourseForm } from "./course-form";

type CourseProps = Dictionary & { links: Links; c: CourseStrings };

/** First screen: the course in one line, its three facts, and the picture of where it goes: from a balanced entry to a certificate. */
export function CourseHero({ c }: CourseProps) {
  return (
    <section className="co-hero" aria-labelledby="h1">
      <div className="wrap">
        <div>
          <p className="kicker" data-enter>{c.kicker}</p>
          <h1 id="h1" className="split">{c.h1}</h1>
          <p className="lead" data-enter>{c.lead}</p>
          <div className="ctas" data-enter>
            <a className="btn lg gold magnetic" href="#register"><svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg><span className="lbl">{c.cta}</span></a>
            <a className="btn lg ghost magnetic" href="#learn"><span className="lbl">{c.ctaMore}</span></a>
          </div>
          <ul className="co-facts" data-enter>
            {[c.fact1, c.fact2, c.fact3].map((f) => <li key={f}><svg aria-hidden="true"><use href="#i-check" /></svg>{f}</li>)}
          </ul>
        </div>
        <figure className="co-art" role="img" aria-label={c.artLabel}>
          <div className="co-cert" aria-hidden="true">
            <svg className="co-cert-mark" viewBox="0 0 368 196"><use href="#i-mark" /></svg>
            <b>{c.artCert}</b>
            <span>{c.artCertOf}</span>
          </div>
          <div className="co-entry" aria-hidden="true">
            <p className="co-entry-h">{c.artEntry}</p>
            <div className="co-row co-row-h"><span>{c.artAcc}</span><span>{c.artDebit}</span><span>{c.artCredit}</span></div>
            <div className="co-row co-line"><span>{c.artCash}</span><b>85,000</b><span /></div>
            <div className="co-row co-line"><span>{c.artSales}</span><span /><b>85,000</b></div>
            <div className="co-row co-total"><span>{c.artTotal}</span><b>85,000</b><b>85,000</b></div>
            <p className="co-ok"><svg><use href="#i-check" /></svg>{c.artOk}</p>
          </div>
        </figure>
      </div>
    </section>
  );
}

const topicIcons: Record<(typeof choices.topics)[number], IconName> = {
  journal: "ledger", sales: "sales", stock: "stock", reports: "modules", currency: "rate", pos: "pos", closing: "shield",
};

/** The topics of the course, the same seven the form asks about. */
export function CourseLearn({ c }: CourseProps) {
  return (
    <section className="co-learn" id="learn" tabIndex={-1} aria-labelledby="learnh">
      <div className="wrap">
        <div className="co-learn-head">
          <h2 id="learnh" className="split">{c.learnH}</h2>
          <p className="lead">{c.learnP}</p>
        </div>
        <ul className="co-topics">
          {choices.topics.map((k) => <li key={k}><Icon name={topicIcons[k]} /><span>{c[`topics_${k}`]}</span></li>)}
        </ul>
      </div>
    </section>
  );
}

/** From sign-up to certificate, on the line the Contact page draws its steps on. */
export function CourseSteps({ c }: CourseProps) {
  const steps: { icon: IconName; h: string; p: string }[] = [
    { icon: "arabic", h: c.s1t, p: c.s1p }, { icon: "merchants", h: c.s2t, p: c.s2p },
    { icon: "devices", h: c.s3t, p: c.s3p }, { icon: "shield", h: c.s4t, p: c.s4p },
  ];
  return (
    <section className="c-next co-steps" id="steps" tabIndex={-1} aria-labelledby="stepsh">
      <div className="wrap">
        <h2 id="stepsh" className="split">{c.stepsH}</h2>
        <p className="lead">{c.stepsP}</p>
        <div className="c-track">
          <div className="c-rail" aria-hidden="true"><span /></div>
          <ol className="c-steps">
            {steps.map((s, i) => (
              <li key={s.h} className="c-step">
                <span className="c-step-dot"><Icon name={s.icon} /></span>
                <span className="c-step-n" aria-hidden="true">{String(i + 1).padStart(2, "0")}</span>
                <h3>{s.h}</h3>
                <p>{s.p}</p>
              </li>
            ))}
          </ol>
        </div>
      </div>
    </section>
  );
}

export function CourseRegister({ c, lang }: CourseProps) {
  const whatsapp = `https://wa.me/${site.whatsappNumber.replace(/\D/g, "")}?text=${encodeURIComponent(c.waText)}`;
  const siteKey = process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY ?? "";
  // Without the bot check's key (a site not set up yet) nobody is asked to fill a form that cannot be sent.
  const open = Boolean(siteKey) || process.env.NODE_ENV !== "production";
  return (
    <section className="co-reg" id="register" tabIndex={-1} aria-labelledby="regh">
      <div className="wrap">
        <div className="co-reg-head">
          <h2 id="regh" className="split">{open ? c.formH : c.closedH}</h2>
          <p className="lead">{open ? c.formP : c.closedP}</p>
        </div>
        {open ? (
          <>
            <noscript><p className="co-nojs">{c.noJs} <a href={whatsapp}>{c.waHelp}</a></p></noscript>
            <CourseForm c={c} lang={lang} siteKey={siteKey} whatsapp={whatsapp} />
          </>
        ) : (
          <a className="btn lg gold magnetic co-closed" href={whatsapp} target="_blank" rel="noopener"><svg aria-hidden="true"><use href="#i-wa" /></svg><span className="lbl">{c.waHelp}</span></a>
        )}
      </div>
    </section>
  );
}

/** The course on the home page: one band that leads to its page. */
export function CourseBand({ lang }: { lang: Locale }) {
  const c = getCourse(lang);
  return (
    <section className="co-band" aria-labelledby="bandh">
      <div className="wrap">
        <div>
          <h2 id="bandh">{c.bandT}</h2>
          <p>{c.bandP}</p>
        </div>
        <a className="btn lg magnetic" href={coursePath(lang)}><svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg><span className="lbl">{c.cta}</span></a>
      </div>
    </section>
  );
}
