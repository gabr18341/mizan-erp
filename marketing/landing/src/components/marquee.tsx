import type { SectionProps } from "./types";

function Row({ items }: { items: string[] }) {
  // Three copies so the scroll-driven loop never shows a gap.
  return [0, 1, 2].flatMap((copy) =>
    items.map((s) => (
      <span key={`${copy}-${s}`}>
        {s}
        <svg viewBox="0 0 368 196" aria-hidden="true"><use href="#i-mark" /></svg>
      </span>
    )),
  );
}

export function Marquee({ t, x }: SectionProps) {
  return (
    <section className="marquee" aria-label={t.mqLabel}>
      <div className="mq-row" id="mq1"><Row items={x.segments} /></div>
      <div className="mq-row" id="mq2"><Row items={[...x.segments].reverse()} /></div>
    </section>
  );
}
