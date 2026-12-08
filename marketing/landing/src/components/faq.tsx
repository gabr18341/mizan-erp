import { faqKeys } from "./structured-data";
import type { SectionProps } from "./types";

export function Faq({ t }: SectionProps) {
  return (
    <section className="faq" id="faq" tabIndex={-1} aria-labelledby="fh">
      <div className="wrap">
        <h2 id="fh" className="split">{t.faqH}</h2>
        <div>
          {faqKeys.map((n) => (
            <details key={n}><summary><span>{t[`q${n}`]}</span><span className="pm" aria-hidden="true"></span></summary><p className="ans">{t[`a${n}`]}</p></details>
          ))}
        </div>
      </div>
    </section>
  );
}
