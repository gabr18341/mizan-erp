import type { SectionProps } from "./types";

export function Modules({ t }: SectionProps) {
  return (
    <section className="mods" id="features" tabIndex={-1} aria-labelledby="mh">
      <div className="mods-pin">
        <div className="wrap mods-head">
          <h2 id="mh" className="split">{t.modsH}</h2>
          <p className="lead">{t.modsLead}</p>
        </div>
        <div className="track" id="track">

          <article className="card">
            <div className="ill"><svg viewBox="0 0 320 200" aria-hidden="true">
              <rect className="fl" x="40" y="20" width="240" height="150" rx="0" /><rect className="ln" x="40" y="20" width="240" height="150" rx="0" />
              <g className="tiles"><rect className="fl" x="56" y="36" width="44" height="34" rx="0" /><rect className="fl" x="108" y="36" width="44" height="34" rx="0" /><rect className="fl" x="160" y="36" width="44" height="34" rx="0" /><rect className="fl" x="56" y="78" width="44" height="34" rx="0" /><rect className="fl" x="108" y="78" width="44" height="34" rx="0" /><rect className="fl" x="160" y="78" width="44" height="34" rx="0" /></g>
              <rect x="214" y="36" width="52" height="118" rx="0" fill="#c8913a" opacity=".2" /><path className="gd" d="M224 52h32M224 66h22M224 80h28" /><rect className="fg" x="222" y="128" width="36" height="16" rx="0" />
              <path className="ln scan" d="M60 136v18M66 136v18M70 136v18M78 136v18M82 136v18M90 136v18M96 136v18M100 136v18M108 136v18M116 136v18M120 136v18" />
              <path className="gd beamline" d="M52 145h120" opacity=".8" />
              <path className="ln" d="M130 182h60" />
            </svg></div>
            <div className="k"><svg aria-hidden="true"><use href="#i-pos" /></svg><h3>{t.m1h}</h3></div>
            <p>{t.m1p}</p>
          </article>

          <article className="card">
            <div className="ill"><svg viewBox="0 0 320 200" aria-hidden="true">
              <rect className="fl" x="60" y="18" width="130" height="164" rx="0" /><rect className="ln" x="60" y="18" width="130" height="164" rx="0" />
              <path className="ln" d="M80 46h70M80 66h90M80 84h60M80 102h90M80 120h50" />
              <path className="gd" d="M80 150h90" /><rect className="fg" x="136" y="140" width="34" height="20" rx="0" opacity=".9" />
              <g className="pop"><rect x="186" y="58" width="92" height="56" rx="0" fill="#155e55" /><path d="M200 114l-6 16 18-12z" fill="#155e55" /><path className="ln" d="M202 78h60M202 94h40" /></g>
            </svg></div>
            <div className="k"><svg aria-hidden="true"><use href="#i-inv" /></svg><h3>{t.m2h}</h3></div>
            <p>{t.m2p}</p>
          </article>

          <article className="card">
            <div className="ill"><svg viewBox="0 0 320 200" aria-hidden="true">
              <g className="boxes">
                <rect className="fl" x="70" y="110" width="70" height="60" rx="0" /><rect className="ln" x="70" y="110" width="70" height="60" rx="0" /><path className="ln" d="M95 110v20h20v-20" />
                <rect className="fl" x="146" y="110" width="70" height="60" rx="0" /><rect className="ln" x="146" y="110" width="70" height="60" rx="0" /><path className="ln" d="M171 110v20h20v-20" />
                <rect className="fl" x="108" y="44" width="70" height="60" rx="0" /><rect className="ln" x="108" y="44" width="70" height="60" rx="0" /><path className="ln" d="M133 44v20h20v-20" />
              </g>
              <g className="tagx"><rect x="210" y="30" width="72" height="60" rx="0" fill="#c8913a" /><path d="M210 48h72" stroke="#072a29" strokeWidth="2" /><path d="M228 24v12M264 24v12" stroke="#c8913a" strokeWidth="4" strokeLinecap="round" /><path d="M226 62h40M226 74h24" stroke="#072a29" strokeWidth="3" strokeLinecap="round" /></g>
              <path className="ln" d="M50 172h220" />
            </svg></div>
            <div className="k"><svg aria-hidden="true"><use href="#i-box" /></svg><h3>{t.m3h}</h3></div>
            <p>{t.m3p}</p>
          </article>

          <article className="card">
            <div className="ill"><svg viewBox="0 0 320 200" aria-hidden="true">
              <rect className="fl" x="40" y="24" width="240" height="152" rx="0" /><path className="ln" d="M160 24v152M40 52h240" />
              <path className="ln" d="M60 74h70M60 94h52M60 114h64" /><path className="ln" d="M190 74h70M190 94h56M190 114h62" />
              <path className="gd" d="M56 146h84M180 146h84" /><rect className="fg" x="96" y="154" width="44" height="10" rx="0" /><rect className="fg" x="220" y="154" width="44" height="10" rx="0" />
              <g className="eq"><circle cx="160" cy="150" r="16" fill="#072a29" stroke="#c8913a" strokeWidth="2" /><path d="M152 146h16M152 154h16" stroke="#c8913a" strokeWidth="2.4" strokeLinecap="round" /></g>
            </svg></div>
            <div className="k"><svg aria-hidden="true"><use href="#i-book" /></svg><h3>{t.m4h}</h3></div>
            <p>{t.m4p}</p>
          </article>

          <article className="card">
            <div className="ill"><svg viewBox="0 0 320 200" aria-hidden="true">
              <g className="truck"><rect className="fl" x="40" y="70" width="120" height="70" rx="0" /><rect className="ln" x="40" y="70" width="120" height="70" rx="0" /><path className="ln" d="M160 92h36l22 24v24h-58z" /><circle cx="74" cy="148" r="12" fill="#072a29" stroke="#dcedea" strokeWidth="2" /><circle cx="190" cy="148" r="12" fill="#072a29" stroke="#dcedea" strokeWidth="2" /></g>
              <g className="coin"><circle cx="252" cy="62" r="28" fill="#c8913a" /><path d="M252 46v32M260 52c-2-3-12-4-14 1s12 6 12 11-11 5-14 1" fill="none" stroke="#072a29" strokeWidth="3" strokeLinecap="round" /></g>
              <path className="ln" d="M24 162h270" strokeDasharray="6 8" />
            </svg></div>
            <div className="k"><svg aria-hidden="true"><use href="#i-truck" /></svg><h3>{t.m5h}</h3></div>
            <p>{t.m5p}</p>
          </article>

          <article className="card">
            <div className="ill"><svg viewBox="0 0 320 200" aria-hidden="true">
              <g className="cal"><rect className="fl" x="130" y="30" width="150" height="140" rx="0" /><rect className="ln" x="130" y="30" width="150" height="140" rx="0" /><path className="ln" d="M130 60h150" />
                <g className="days"><circle cx="156" cy="84" r="8" fill="#c8913a" /><circle cx="186" cy="84" r="8" fill="#c8913a" /><circle cx="216" cy="84" r="8" fill="#c8913a" /><circle cx="246" cy="84" r="8" className="fl" /><circle cx="156" cy="112" r="8" fill="#c8913a" /><circle cx="186" cy="112" r="8" className="fl" /><circle cx="216" cy="112" r="8" fill="#c8913a" /><circle cx="246" cy="112" r="8" fill="#c8913a" /><circle cx="156" cy="140" r="8" fill="#c8913a" /><circle cx="186" cy="140" r="8" fill="#c8913a" /></g></g>
              <circle cx="76" cy="74" r="22" className="fl" /><circle className="ln" cx="76" cy="74" r="22" /><path className="ln" d="M38 150c0-22 17-38 38-38s38 16 38 38" />
            </svg></div>
            <div className="k"><svg aria-hidden="true"><use href="#i-team" /></svg><h3>{t.m6h}</h3></div>
            <p>{t.m6p}</p>
          </article>

        </div>
        <div className="mods-bar" aria-hidden="true"><i id="modsBar"></i></div>
      </div>
    </section>
  );
}
