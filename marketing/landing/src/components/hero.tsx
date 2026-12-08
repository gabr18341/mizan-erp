import type { SectionProps } from "./types";

export function Hero({ t, links }: SectionProps) {
  return (
    <section className="hero" aria-labelledby="h1">
      <div className="wrap">
        <div>
          <p className="kicker">{t.kicker}</p>
          <h1 id="h1" className="split">{t.h1}</h1>
          <p className="lead fade">{t.heroLead}</p>
          <div className="ctas fade">
            <a className="btn lg gold magnetic" href={links.signup}><svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg><span className="lbl">{t.cta1}</span></a>
            <a className="btn lg ghost magnetic" href={links.whatsapp} target="_blank" rel="noopener"><svg aria-hidden="true"><use href="#i-wa" /></svg><span className="lbl">{t.cta2}</span></a>
          </div>
          <p className="note fade">{t.heroNote}</p>
        </div>

        <div className="scale" id="scale">
          <svg viewBox="-50 0 660 540" role="img" aria-label={t.scaleAlt}>
            <defs>
              <linearGradient id="gGold" x1="0" x2="0" y1="0" y2="1"><stop offset="0" stopColor="#E58A4C" /><stop offset="1" stopColor="#9C4813" /></linearGradient>
              <linearGradient id="gPan" x1="0" x2="0" y1="0" y2="1"><stop offset="0" stopColor="#2E6F73" /><stop offset="1" stopColor="#0E3234" /></linearGradient>
              <radialGradient id="gGlow"><stop offset="0" stopColor="#C6601F" stopOpacity=".35" /><stop offset="1" stopColor="#C6601F" stopOpacity="0" /></radialGradient>
            </defs>
            <ellipse cx="280" cy="150" rx="0" ry="120" fill="url(#gGlow)" />
            {/* base & post */}
            <ellipse cx="280" cy="500" rx="120" ry="16" fill="#05080A" opacity=".7" />
            <path d="M210 494h140l-16-30H226z" fill="#C6601F" />
            <rect x="272" y="128" width="16" height="338" rx="0" fill="#C6601F" />
            <rect x="276" y="128" width="3" height="338" fill="#F3C9A6" opacity=".55" />
            {/* beam */}
            <g id="beam">
              <rect x="56" y="113" width="448" height="12" rx="0" fill="#C6601F" />
              <rect x="60" y="114" width="440" height="3" rx="0" fill="#F3C9A6" opacity=".6" />
              <circle cx="60" cy="119" r="9" fill="#9C4813" /><circle cx="500" cy="119" r="9" fill="#9C4813" />
            </g>
            <circle cx="280" cy="119" r="17" fill="#E58A4C" /><circle cx="280" cy="119" r="7" fill="#6B3010" />
            {/* check */}
            <g id="ok" opacity="0">
              <circle cx="280" cy="58" r="24" fill="#1A4E51" stroke="#C6601F" strokeWidth="2" />
              <path d="M269 58l7 7 14-14" fill="none" stroke="#C6601F" strokeWidth="3.2" strokeLinecap="round" strokeLinejoin="round" />
            </g>
            {/* pans */}
            <g id="panL" transform="translate(60 119)">
              <path d="M0 0L-82 150M0 0L82 150" stroke="#C6601F" strokeWidth="1.6" opacity=".8" />
              <g className="load" id="loadL"></g>
              <path d="M-100 150Q0 222 100 150z" fill="#2E6F73" />
              <ellipse cx="0" cy="150" rx="100" ry="13" fill="none" stroke="#C6601F" strokeWidth="5" />
              <text x="0" y="246" textAnchor="middle" fill="#EADCC8" fontSize="20" fontWeight="500">{t.panL}</text>
            </g>
            <g id="panR" transform="translate(500 119)">
              <path d="M0 0L-82 150M0 0L82 150" stroke="#C6601F" strokeWidth="1.6" opacity=".8" />
              <g className="load" id="loadR"></g>
              <path d="M-100 150Q0 222 100 150z" fill="#2E6F73" />
              <ellipse cx="0" cy="150" rx="100" ry="13" fill="none" stroke="#C6601F" strokeWidth="5" />
              <text x="0" y="246" textAnchor="middle" fill="#EADCC8" fontSize="20" fontWeight="500">{t.panR}</text>
            </g>
          </svg>
        </div>
      </div>
      <span className="scroll-cue" aria-hidden="true"></span>
    </section>
  );
}
