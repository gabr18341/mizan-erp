import type { ReactNode } from "react";

type Variant = "plain" | "results" | "chips";
const CLASS: Record<Variant, string> = { plain: "mz-list", results: "mz-results", chips: "mz-chips" };

/** A list. `plain` = ruled rows; `results` = a bordered result list; `chips` = wrapping inline items. */
export function List({ variant = "plain", children }: { variant?: Variant; children: ReactNode }) {
  return <ul className={CLASS[variant]}>{children}</ul>;
}

export function ListItem({ children, ...rest }: { children: ReactNode } & { "data-testid"?: string }) {
  return <li {...rest}>{children}</li>;
}

/** Term and value pairs (a cost block). */
export function DescriptionList({ items }: { items: { term: ReactNode; value: ReactNode }[] }) {
  return (
    <dl className="mz-dl">
      {items.map((it, i) => (
        <div className="mz-dl__row" key={i}>
          <dt className="mz-dl__term">{it.term}</dt>
          <dd className="mz-dl__value">{it.value}</dd>
        </div>
      ))}
    </dl>
  );
}

/** A removable chip (a barcode). The remove button needs its own accessible name. */
export function Chip({ children, removeLabel, onRemove, note }: { children: ReactNode; removeLabel: string; onRemove: () => void; note?: ReactNode }) {
  return (
    <li className="mz-chip">
      {children}
      <button type="button" aria-label={removeLabel} onClick={onRemove}>×</button>
      {note}
    </li>
  );
}
