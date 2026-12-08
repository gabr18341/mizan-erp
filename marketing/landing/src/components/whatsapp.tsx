import type { SectionProps } from "./types";

export function WhatsApp({ t }: SectionProps) {
  return (
    <section className="wa" aria-labelledby="wh">
      <div className="wa-pin">
      <div className="wrap">
        <div>
          <h2 id="wh" className="split">{t.waH}</h2>
          <p className="lead" style={{ marginTop: "22px" }}>{t.waLead}</p>
        </div>
        <div className="chat" id="chat" aria-hidden="true">
          <div className="chat-h"><span className="av">م</span><div><b>{t.shop}</b><small>{t.via}</small></div></div>
          <div className="bub" id="b1"><span>{t.msg1}</span>
            <div className="inv"><svg><use href="#i-doc" /></svg><div><b>{t.invT}</b><small>INV-KH-000123 · SDG 85,000</small></div></div>
          </div>
          <div className="typing" id="typing"><i></i><i></i><i></i></div>
          <div className="bub me" id="b2">{t.msg2}</div>
          <div className="typing" id="typing2"><i></i><i></i><i></i></div>
          <div className="bub" id="b3"><span>{t.msg3}</span>
            <div className="inv"><svg><use href="#i-doc" /></svg><div><b>{t.stmtT}</b><small>SDG 85,000 · 0 due</small></div></div>
          </div>
        </div>
      </div>
      </div>
    </section>
  );
}
