import type { ReactNode } from "react";
import { Icon } from "./Icon";
import type { IconName } from "./Icon";

export type Fact = { label: ReactNode; value: ReactNode; icon?: IconName; hint?: ReactNode; tone?: "warn" | "good" };

/**
 * Facts as a ruled grid of label / value cells instead of a sentence (the date, the customer, the total, …): each cell reads on its
 * own, the values line up, and it folds to one column on a phone. A <dl>, so a screen reader reads each label with its value.
 */
export function FactGrid({ items, columns = 3 }: { items: Fact[]; columns?: 2 | 3 | 4 }) {
  return (
    <dl className={`mz-facts mz-facts--${columns}`}>
      {items.map((f, i) => (
        <div key={i} className={["mz-fact", f.tone ? `mz-fact--${f.tone}` : ""].filter(Boolean).join(" ")}>
          <dt className="mz-fact__label">{f.icon ? <Icon name={f.icon} size="sm" /> : null}{f.label}</dt>
          <dd className="mz-fact__value">{f.value}</dd>
          {f.hint ? <dd className="mz-fact__hint">{f.hint}</dd> : null}
        </div>
      ))}
    </dl>
  );
}
