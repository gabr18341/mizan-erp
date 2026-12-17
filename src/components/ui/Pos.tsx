import type { ReactNode } from "react";

// The point-of-sale screen's frame (T004 Task 8, PRD 04 §5.2): a full-height work area for a till, on top of the design tokens.
// Server-safe; the screen itself is a client component in features/pos.

/**
 * The till: a status bar on top, the products (main, at the start) and the cart with its totals and actions (side, at the end), like a
 * shop's counter. Stacks on a phone, where `bottom` (PosMobileBar) stays at the foot of the screen. `sideId` lets that bar jump to the cart.
 */
export function PosShell({ bar, main, side, label, bottom, sideId, sideLabel }: {
  bar: ReactNode; main: ReactNode; side: ReactNode; label: string; bottom?: ReactNode; sideId?: string; sideLabel?: string;
}) {
  return (
    <div className={`mz-pos${bottom ? " mz-pos--mbar" : ""}`} aria-label={label}>
      {bar}
      <main className="mz-pos__main">{main}</main>
      <aside className="mz-pos__side" id={sideId} aria-label={sideLabel} tabIndex={sideId ? -1 : undefined}>{side}</aside>
      {bottom}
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

/** A block of the side panel (the actions, the held carts). */
export function PosPanel({ children }: { children: ReactNode }) {
  return <section className="mz-pos__panel">{children}</section>;
}
