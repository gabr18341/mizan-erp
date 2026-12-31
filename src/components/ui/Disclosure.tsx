import type { ReactNode } from "react";

/** What few readers need, behind its title: the browser's own <details>, so it opens without script and the page's search finds it. */
export function Disclosure({ title, children }: { title: string; children: ReactNode }) {
  return (
    <details className="mz-disclosure">
      <summary className="mz-disclosure__title">{title}</summary>
      <div className="mz-disclosure__body">{children}</div>
    </details>
  );
}
