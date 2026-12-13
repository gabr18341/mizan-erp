import type { SectionProps } from "./types";

/**
 * The merchant survey: a short Google Form that opens in a new tab. The two question cards are a preview of the
 * form, not a form: they are hidden from screen readers and take no pointer, and the checked answers are drawn
 * in the markup, so the section is complete without the script (landing-effects only animates it).
 */
export function Survey({ t, links }: SectionProps) {
  if (!links.survey) return null;
  const cards = [
    { q: t.svQ1, a: [t.svQ1a, t.svQ1b, t.svQ1c], pick: 0 },
    { q: t.svQ2, a: [t.svQ2a, t.svQ2b, t.svQ2c], pick: 1 },
  ];
  return (
    <section className="sv" id="survey" tabIndex={-1} aria-labelledby="svh">
      <div className="wrap">
        <div className="sv-copy">
          <p className="kicker">{t.svKicker}</p>
          <h2 id="svh" aria-label={`${t.svH1} ${t.svH2}`}>
            <span className="sv-l1"><span className="w" aria-hidden="true"><span>{t.svH1}</span></span></span>
            <span className="sv-l2"><span className="w" aria-hidden="true"><span>{t.svH2}</span></span></span>
          </h2>
          <p className="lead">{t.svLead}</p>
          <div className="ctas">
            <a className="btn lg gold magnetic" href={links.survey} target="_blank" rel="noopener">
              <svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg>
              <span className="lbl">{t.svCta}</span>
              <span className="sr">{t.svNewTab}</span>
            </a>
          </div>
          <p className="sv-note">
            <svg aria-hidden="true" viewBox="0 0 24 24"><rect x="5" y="10.5" width="14" height="10" rx="1" fill="none" stroke="currentColor" strokeWidth="1.8" /><path d="M8.5 10.5V7.5a3.5 3.5 0 0 1 7 0v3" fill="none" stroke="currentColor" strokeWidth="1.8" /></svg>
            {t.svNote}
          </p>
        </div>

        <div className="sv-art" aria-hidden="true">
          <div className="sv-clock">
            <svg viewBox="0 0 220 220">
              <circle className="sv-ring" cx="110" cy="110" r="104" />
              <circle className="sv-disc" cx="110" cy="110" r="86" />
            </svg>
            <p><b>{t.svMin}</b><span>{t.svMinLbl}</span></p>
          </div>
          {cards.map((c, i) => (
            <div className={`sv-card sv-card${i + 1}`} key={c.q}>
              <small>{t.svSample}</small>
              <p className="sv-q">{c.q}</p>
              <ul>
                {c.a.map((a, j) => (
                  <li key={a} className={j === c.pick ? "on" : undefined}><i /><span>{a}</span></li>
                ))}
              </ul>
            </div>
          ))}
        </div>
      </div>
    </section>
  );
}
