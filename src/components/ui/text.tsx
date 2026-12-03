import type { ReactNode } from "react";
import { Eyebrow } from "./Eyebrow";

const CLASS = { body: "mz-body", meta: "mz-meta", code: "mz-code", num: "mz-num", label: "mz-field__label" } as const;

/** Body text (`body`), a quieter note (`meta`), a Latin code (`code`), a figure (`num`) or a small label (`label`). */
export function Text({ variant = "body", as, testId, children }: { variant?: keyof typeof CLASS; as?: "p" | "span"; testId?: string; children: ReactNode }) {
  const Tag = as ?? (variant === "body" || variant === "meta" ? "p" : "span");
  return <Tag className={CLASS[variant]} data-testid={testId}>{children}</Tag>;
}

/** Text for screen readers only (adds the item's name to a repeated button, for example). */
export function SrOnly({ children }: { children: ReactNode }) {
  return <span className="mz-sr">{children}</span>;
}

/** `page` is the one h1 of a screen; `feature` heads a section inside it. */
export function Heading({ level = "feature", id, children }: { level?: "page" | "feature"; id?: string; children: ReactNode }) {
  return level === "page" ? <h1 id={id} className="mz-h-page">{children}</h1> : <h2 id={id} className="mz-h-feature">{children}</h2>;
}

/** Top of every screen: eyebrow, title, optional intro line and actions. `noPrint` hides it on paper. */
export function PageHeader({ eyebrow, title, intro, actions, noPrint }: { eyebrow?: ReactNode; title: ReactNode; intro?: ReactNode; actions?: ReactNode; noPrint?: boolean }) {
  return (
    <div className={noPrint ? "mz-no-print" : undefined}>
      {eyebrow ? <Eyebrow>{eyebrow}</Eyebrow> : null}
      <Heading level="page">{title}</Heading>
      {intro ? <Text>{intro}</Text> : null}
      {actions ? <div className="mz-row">{actions}</div> : null}
    </div>
  );
}
