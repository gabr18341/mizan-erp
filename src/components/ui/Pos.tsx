import type { ReactNode } from "react";

// The point-of-sale screen's frame (T004 Task 8, PRD 04 §5.2): a full-height work area for a till, on top of the design tokens.
// Server-safe; the screen itself is a client component in features/pos.

/** The till: a status bar on top, the cart (main) and the totals and actions (side). Stacks on a phone. */
export function PosShell({ bar, main, side, label }: { bar: ReactNode; main: ReactNode; side: ReactNode; label: string }) {
  return (
    <div className="mz-pos" aria-label={label}>
      {bar}
      <main className="mz-pos__main">{main}</main>
      <aside className="mz-pos__side">{side}</aside>
    </div>
  );
}

/** «متصل» / «بدون اتصال — N فاتورة في الانتظار»: always visible, announced politely when it changes. */
export function ConnectionBar({ tone, title, children, action }: {
  tone: "online" | "offline" | "syncing" | "problem";
  /** the terminal and the cashier, at the start of the bar */
  title: ReactNode;
  children: ReactNode;
  action?: ReactNode;
}) {
  return (
    <header className={`mz-pos__bar mz-pos__bar--${tone}`}>
      <span className="mz-pos__title">{title}</span>
      <span className="mz-pos__conn" role="status" aria-live="polite">
        <span className="mz-pos__dot" aria-hidden="true" />
        {children}
      </span>
      {action ? <span className="mz-pos__bar-action">{action}</span> : null}
    </header>
  );
}

/** The amount due, large and tabular; `testId` lets a check read it. */
export function TotalDisplay({ label, value, sub, testId }: { label: string; value: string; sub?: ReactNode; testId?: string }) {
  return (
    <div className="mz-pos__total">
      <span className="mz-pos__total-label">{label}</span>
      <output className="mz-pos__total-value" data-testid={testId} dir="ltr">{value}</output>
      {sub ? <span className="mz-pos__total-sub">{sub}</span> : null}
    </div>
  );
}

/** Quick buttons for the items sold most (bread, vegetables): a grid of large targets. */
export function QuickGrid({ label, items }: { label: string; items: { id: string; label: string; onPick: () => void }[] }) {
  if (items.length === 0) return null;
  return (
    <nav className="mz-pos__quick" aria-label={label}>
      {items.map((i) => (
        <button key={i.id} type="button" className="mz-pos__quick-btn" onClick={i.onPick}>{i.label}</button>
      ))}
    </nav>
  );
}

/** A block of the side panel (the actions, the held carts). */
export function PosPanel({ children }: { children: ReactNode }) {
  return <section className="mz-pos__panel">{children}</section>;
}
