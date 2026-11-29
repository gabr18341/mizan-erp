import type { SectionProps } from "./types";

export function Faq({ t }: SectionProps) {
  return (
    <section className="faq" id="faq" tabIndex={-1} aria-labelledby="fh">
      <div className="wrap">
        <h2 id="fh" className="split">{t.faqH}</h2>
        <div>
          <details><summary><span>{t.q1}</span><span className="pm" aria-hidden="true"></span></summary><p className="ans">{t.a1}</p></details>
          <details><summary><span>{t.q2}</span><span className="pm" aria-hidden="true"></span></summary><p className="ans">{t.a2}</p></details>
          <details><summary><span>{t.q3}</span><span className="pm" aria-hidden="true"></span></summary><p className="ans">{t.a3}</p></details>
          <details><summary><span>{t.q4}</span><span className="pm" aria-hidden="true"></span></summary><p className="ans">{t.a4}</p></details>
          <details><summary><span>{t.q5}</span><span className="pm" aria-hidden="true"></span></summary><p className="ans">{t.a5}</p></details>
          <details><summary><span>{t.q6}</span><span className="pm" aria-hidden="true"></span></summary><p className="ans">{t.a6}</p></details>
        </div>
      </div>
    </section>
  );
}
