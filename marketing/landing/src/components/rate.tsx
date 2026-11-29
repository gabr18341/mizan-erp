import { RATE_ITEMS, START_RATE, fmt, round50 } from "@/lib/demo";
import type { SectionProps } from "./types";

export function Rate({ t }: SectionProps) {
  return (
    <section className="scene rate" aria-labelledby="rh">
      <div className="scene-pin">
        <div className="wrap">
          <div>
            <h2 id="rh" className="split">{t.rateH}</h2>
            <p className="lead">{t.rateLead}</p>
          </div>
          <div className="board" id="board">
            <div className="rate-big">
              <div><small>{t.rateLbl}</small><strong id="rateNum">{fmt(START_RATE)}</strong></div>
              <span className="unit">{t.sdgUnit}</span>
            </div>
            <div className="rows" id="rows">
              {RATE_ITEMS.map((it, i) => (
                <div className="row" key={it.k}>
                  <span>{t[it.k]}</span>
                  <span className="usd">${it.usd.toFixed(2)}</span>
                  <span className="sdg" id={`sdg${i}`}>{fmt(round50(it.usd * START_RATE))}</span>
                </div>
              ))}
            </div>
            <p className="tiny">{t.rateNote}</p>
          </div>
        </div>
      </div>
    </section>
  );
}
