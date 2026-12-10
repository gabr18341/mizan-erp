import type { HTMLAttributes, ReactNode } from "react";

type Plain<T extends HTMLElement = HTMLDivElement> = Omit<HTMLAttributes<T>, "className" | "style">;

/** Vertical rhythm: children stacked with the standard gap. `lg` separates the sections of a page. */
export function Stack({ gap = "md", noPrint, children, ...rest }: { gap?: "md" | "lg"; noPrint?: boolean; children: ReactNode } & Plain) {
  const cls = ["mz-stack", gap === "lg" ? "mz-stack--lg" : "", noPrint ? "mz-no-print" : ""].filter(Boolean).join(" ");
  return <div className={cls} {...rest}>{children}</div>;
}

/** Horizontal group that wraps on a narrow screen (buttons, a field next to its button). */
export function Row({ noPrint, children, ...rest }: { noPrint?: boolean; children: ReactNode } & Plain) {
  return <div className={noPrint ? "mz-row mz-no-print" : "mz-row"} {...rest}>{children}</div>;
}

/** Row actions, aligned to the end. */
export function Actions({ children, ...rest }: { children: ReactNode } & Plain) {
  return <div className="mz-actions" {...rest}>{children}</div>;
}

/** Two columns from tablet up, one on a phone. */
export function Columns({ children, ...rest }: { children: ReactNode } & Plain) {
  return <div className="mz-grid-2" {...rest}>{children}</div>;
}

/** A child of a Row that takes the free width (a search box before its buttons). */
export function Grow({ basis = 200, children }: { basis?: number; children: ReactNode }) {
  return <div style={{ flex: `1 1 ${basis}px` }}>{children}</div>;
}

/** A bordered group inside a card (one unit of an item). */
export function Panel({ children, ...rest }: { children: ReactNode } & Plain) {
  return <div className="mz-unit-box" {...rest}>{children}</div>;
}

/** Filter controls in an auto-fit grid. */
export function FilterBar({ children, ...rest }: { children: ReactNode } & Plain) {
  return <div className="mz-filters" {...rest}>{children}</div>;
}

/** Save bar kept in view at the bottom of a long form (above the bottom navigation on a phone). */
export function StickyBar({ children }: { children: ReactNode }) {
  return <div className="mz-sticky-bar">{children}</div>;
}

/** Hidden when printing. */
export function NoPrint({ children }: { children: ReactNode }) {
  return <div className="mz-no-print">{children}</div>;
}

/** Shown on paper only (a report's print header: company, report, scope, when); hidden on screen. */
export function PrintOnly({ children }: { children: ReactNode }) {
  return <div className="mz-print-only">{children}</div>;
}

/** Shows a print layout on screen as a scaled preview (the sheet itself prints at full size). */
export function PrintPreview({ children }: { children: ReactNode }) {
  return <div className="mz-label-preview">{children}</div>;
}

/**
 * A page that is one printable document, without the app shell (the public share link): a centred A4-wide sheet on the ground
 * colour; on paper the sheet is the page (no border, no padding of its own: the @page margin applies).
 */
export function PaperFrame({ children }: { children: ReactNode }) {
  return (
    <main className="mz-paper">
      <article className="mz-paper__sheet">{children}</article>
    </main>
  );
}
