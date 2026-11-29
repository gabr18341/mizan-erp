import type { SectionProps } from "./types";

export function People({ t }: SectionProps) {
  return (
    <section className="people" aria-labelledby="ph">
      <div className="wrap">
        <h2 id="ph" className="split">{t.pplH}</h2>
        <p className="lead" style={{ marginTop: "22px" }}>{t.pplLead}</p>
        <div className="stack" id="stack">
          <article className="pcard">
            <div><span className="tag">{t.p1t}</span><h3>{t.p1h}</h3><p>{t.p1p}</p></div>
            <div className="ill2"><svg viewBox="0 0 300 225" aria-hidden="true"><rect x="96" y="14" width="108" height="198" rx="0" fill="#0e4a48" stroke="#dcedea" strokeOpacity=".3" /><rect x="110" y="40" width="80" height="40" rx="0" fill="#c8913a" /><g className="bars"><rect x="114" y="150" width="12" height="40" rx="0" fill="#dcedea" opacity=".5" /><rect x="132" y="130" width="12" height="60" rx="0" fill="#dcedea" opacity=".6" /><rect x="150" y="140" width="12" height="50" rx="0" fill="#dcedea" opacity=".7" /><rect x="168" y="112" width="12" height="78" rx="0" fill="#c8913a" /></g><rect x="110" y="92" width="80" height="8" rx="0" fill="#dcedea" opacity=".35" /><rect x="110" y="106" width="56" height="8" rx="0" fill="#dcedea" opacity=".25" /></svg></div>
          </article>
          <article className="pcard">
            <div><span className="tag">{t.p2t}</span><h3>{t.p2h}</h3><p>{t.p2p}</p></div>
            <div className="ill2"><svg viewBox="0 0 300 225" aria-hidden="true"><rect x="40" y="30" width="220" height="150" rx="0" fill="#fff" stroke="#0b3b3a" strokeOpacity=".2" /><g fill="#dcedea"><rect x="56" y="46" width="46" height="36" rx="0" /><rect x="108" y="46" width="46" height="36" rx="0" /><rect x="56" y="88" width="46" height="36" rx="0" /><rect x="108" y="88" width="46" height="36" rx="0" /><rect x="56" y="130" width="46" height="36" rx="0" /><rect x="108" y="130" width="46" height="36" rx="0" /></g><rect x="166" y="46" width="78" height="120" rx="0" fill="#0b3b3a" /><g className="pin" fill="#c8913a"><circle cx="186" cy="80" r="5" /><circle cx="200" cy="80" r="5" /><circle cx="214" cy="80" r="5" /><circle cx="228" cy="80" r="5" /></g><rect x="176" y="138" width="58" height="18" rx="0" fill="#c8913a" /><rect x="120" y="190" width="60" height="10" rx="0" fill="#0b3b3a" opacity=".2" /></svg></div>
          </article>
          <article className="pcard">
            <div><span className="tag">{t.p3t}</span><h3>{t.p3h}</h3><p>{t.p3p}</p></div>
            <div className="ill2"><svg viewBox="0 0 300 225" aria-hidden="true"><rect x="50" y="30" width="200" height="160" rx="0" fill="#fff" /><path d="M150 30v160M50 60h200" stroke="#0b3b3a" strokeOpacity=".25" strokeWidth="2" /><g stroke="#0b3b3a" strokeOpacity=".45" strokeWidth="5" strokeLinecap="round" className="ledger"><path d="M68 82h60M68 102h44M68 122h52M168 82h60M168 102h48M168 122h56" /></g><path d="M66 160h66M166 160h66" stroke="#c8913a" strokeWidth="5" strokeLinecap="round" /><circle cx="150" cy="160" r="15" fill="#0b3b3a" /><path d="M143 156h14M143 164h14" stroke="#c8913a" strokeWidth="2.4" strokeLinecap="round" /></svg></div>
          </article>
        </div>
      </div>
    </section>
  );
}
