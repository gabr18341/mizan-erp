import type { SectionProps } from "./types";

export function Statement({ t }: SectionProps) {
  return (
    <section className="statement">
      <div className="wrap">
        <p id="statement">{t.statement}</p>
      </div>
    </section>
  );
}
