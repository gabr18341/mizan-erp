import type { SectionProps } from "./types";

export function Pricing({ t, links }: SectionProps) {
  return (
    <section className="pricing" id="pricing" tabIndex={-1} aria-labelledby="prh">
      <div className="wrap">
        <div className="ptop">
          <div>
            <h2 id="prh" className="split">{t.prH}</h2>
            <p className="lead" style={{ marginTop: "18px" }}>{t.prLead}</p>
          </div>
          <div className="toggle" role="group" aria-label={t.billLabel}>
            <span className="knob" id="knob"></span>
            <button type="button" aria-pressed="true" data-bill="m"><span>{t.monthly}</span></button>
            <button type="button" aria-pressed="false" data-bill="y"><span>{t.yearly}</span><small>{t.save}</small></button>
          </div>
        </div>
        <div className="plans" id="plans">
          <article className="plan">
            <div><h3>{t.pl1}</h3><p className="for">{t.pl1f}</p></div>
            <div><div className="price"><strong data-m="12" data-y="10">$12</strong><span>{t.perMo}</span></div><p className="billed" data-monthly="12"></p></div>
            <ul>
              <li><svg aria-hidden="true"><use href="#i-check" /></svg><span>{t.f1a}</span></li>
              <li><svg aria-hidden="true"><use href="#i-check" /></svg><span>{t.f1b}</span></li>
              <li><svg aria-hidden="true"><use href="#i-check" /></svg><span>{t.f1c}</span></li>
              <li><svg aria-hidden="true"><use href="#i-check" /></svg><span>{t.f1d}</span></li>
            </ul>
            <a className="btn" href={links.signup}><span className="lbl">{t.plCta}</span></a>
          </article>
          <article className="plan hot">
            <span className="badge">{t.popular}</span>
            <div><h3>{t.pl2}</h3><p className="for">{t.pl2f}</p></div>
            <div><div className="price"><strong data-m="29" data-y="24">$29</strong><span>{t.perMo}</span></div><p className="billed" data-monthly="29"></p></div>
            <ul>
              <li><svg aria-hidden="true"><use href="#i-check" /></svg><span>{t.f2a}</span></li>
              <li><svg aria-hidden="true"><use href="#i-check" /></svg><span>{t.f2b}</span></li>
              <li><svg aria-hidden="true"><use href="#i-check" /></svg><span>{t.f2c}</span></li>
              <li><svg aria-hidden="true"><use href="#i-check" /></svg><span>{t.f2d}</span></li>
            </ul>
            <a className="btn" href={links.signup}><span className="lbl">{t.plCta}</span></a>
          </article>
          <article className="plan">
            <div><h3>{t.pl3}</h3><p className="for">{t.pl3f}</p></div>
            <div><div className="price"><strong data-m="59" data-y="49">$59</strong><span>{t.perMo}</span></div><p className="billed" data-monthly="59"></p></div>
            <ul>
              <li><svg aria-hidden="true"><use href="#i-check" /></svg><span>{t.f3a}</span></li>
              <li><svg aria-hidden="true"><use href="#i-check" /></svg><span>{t.f3b}</span></li>
              <li><svg aria-hidden="true"><use href="#i-check" /></svg><span>{t.f3c}</span></li>
              <li><svg aria-hidden="true"><use href="#i-check" /></svg><span>{t.f3d}</span></li>
            </ul>
            <a className="btn" href={links.signup}><span className="lbl">{t.plCta}</span></a>
          </article>
        </div>
        <p className="pnote">{t.prNote}</p>
      </div>
    </section>
  );
}
