import { SHIFT_BASE, TICKETS, fmt } from "@/lib/demo";
import type { SectionProps } from "./types";

export function Offline({ t }: SectionProps) {
  return (
    <section className="scene" id="offline" tabIndex={-1} aria-labelledby="oh">
      <div className="scene-pin">
        <div className="wrap">
          <div>
            <h2 id="oh" className="split">{t.offH}</h2>
            <p className="lead">{t.offLead}</p>
            <ol className="steps" id="offSteps">
              <li className="on"><b>1</b><span>{t.st1}</span></li>
              <li><b>2</b><span>{t.st2}</span></li>
              <li><b>3</b><span>{t.st3}</span></li>
            </ol>
          </div>
          <div className="phone" id="phone" aria-hidden="true">
            <div className="ph-top"><span className="pill"><i></i><span id="pillTxt">{t.online}</span></span><span className="sig"><i></i><i></i><i></i><i></i></span></div>
            <div className="ph-total"><small>{t.today}</small><strong id="phTotal" dir="ltr">{fmt(SHIFT_BASE)}</strong></div>
            <div className="queue" id="queue">
              {TICKETS.map((tk) => (
                <div className="tk" key={tk.n}>
                  <span>{t[tk.p]} <em>{t.saved}</em></span>
                  <span>{tk.n} · {tk.a}</span>
                </div>
              ))}
            </div>
            <div className="ph-foot"><svg><use href="#i-cloud" /></svg><span id="qTxt">{t.synced}</span></div>
          </div>
        </div>
      </div>
    </section>
  );
}
