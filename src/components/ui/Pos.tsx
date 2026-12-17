import NextLink from "next/link";
import type { ReactNode } from "react";
import { Icon } from "./Icon";
import type { IconName } from "./Icon";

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

/** The amount due, large and tabular; `testId` lets a check read it. `note`: what still stops the sale (a line without a price). */
export function TotalDisplay({ label, value, sub, testId, note }: { label: string; value: string; sub?: ReactNode; testId?: string; note?: ReactNode }) {
  return (
    <div className="mz-pos__total">
      <span className="mz-pos__total-label">{label}</span>
      <output className="mz-pos__total-value" data-testid={testId} dir="ltr">{value}</output>
      {sub ? <span className="mz-pos__total-sub">{sub}</span> : null}
      {note ? <span className="mz-pos__total-note">{note}</span> : null}
    </div>
  );
}

/**
 * The sale just made (H3), in the total's place until the next item: the change to give back as the large figure (`figure`; none = the sale
 * needed no change and `label` is the large line), the invoice number and the actions on it (print again, WhatsApp). Not a live region:
 * the till's status line announces the sale.
 */
export function LastSaleDisplay({ label, figure, number, actions, testId }: {
  label: string; figure?: string | null; number: string; actions: ReactNode; testId?: string;
}) {
  return (
    <section className="mz-pos__sold" data-testid={testId} aria-label={label}>
      {figure ? (
        <>
          <span className="mz-pos__sold-label">{label}</span>
          <span className="mz-pos__sold-value" dir="ltr">{figure}</span>
        </>
      ) : <span className="mz-pos__sold-value mz-pos__sold-value--text">{label}</span>}
      <span className="mz-pos__sold-number">{number}</span>
      <span className="mz-pos__sold-actions">{actions}</span>
    </section>
  );
}

/** A link styled as a secondary button that opens in a new tab (an address outside the till: WhatsApp). */
export function PosOutLink({ href, icon, children, testId, ghost }: { href: string; icon?: IconName; children: ReactNode; testId?: string;
  /** a quiet link (the status bar), not a button's outline */ ghost?: boolean }) {
  return (
    <NextLink className={ghost ? "mz-btn mz-btn--ghost" : "mz-btn"} href={href} target="_blank" rel="noopener noreferrer" data-testid={testId}>
      {icon ? <Icon name={icon} size="sm" /> : null}
      {children}
    </NextLink>
  );
}

/** A shortcut key next to a button's label, shown only where there is a keyboard (hidden on a touchscreen: pointer coarse). */
export function KeyHint({ k }: { k: string }) {
  return <kbd className="mz-pos-key" aria-hidden="true">{k}</kbd>;
}

/** A block of the side panel (the actions, the held carts). */
export function PosPanel({ children }: { children: ReactNode }) {
  return <section className="mz-pos__panel">{children}</section>;
}

/**
 * Two to six touch-sized choices in a row (the pay dialog's methods, the drawer's accounts): each a button; `pressed` marks the ones in use
 * (aria-pressed; undefined = a plain action, as «نقداً» which only moves the focus).
 */
export function PosChoices({ label, options, onChoose, disabled }: {
  label: string; options: { id: string; label: string; pressed?: boolean }[]; onChoose: (id: string) => void;
  /** all off for a moment (the pay dialog reads the cart again after a customer was picked) */
  disabled?: boolean;
}) {
  return (
    <div className="mz-pos-methods" role="group" aria-label={label}>
      {options.map((o) => (
        <button key={o.id} type="button" className="mz-pos-chip" aria-pressed={o.pressed} disabled={disabled} onClick={() => onChoose(o.id)}>{o.label}</button>
      ))}
    </div>
  );
}

/**
 * The pay dialog's live figure (H4): what the cashier acts on, read politely as it changes. due = still owed or not settled (the danger
 * colour); a label with no value = a sentence (what to change).
 */
export function PosPayFigure({ label, value, due, testId }: { label: string | null; value: string | null; due?: boolean; testId?: string }) {
  return (
    <div className={`mz-pos-preview${due ? " mz-pos-preview--due" : ""}`} role="status" aria-live="polite" data-testid={testId}>
      {label ? <span className="mz-pos-preview__label">{label}</span> : null}
      {label && value ? <span className="mz-pos-preview__value" dir="ltr">{value}</span> : null}
    </div>
  );
}

/** The till's status line under the scan field (read politely); warn = a refusal the cashier must act on (the danger colour). */
export function PosStatusLine({ warn, children }: { warn?: boolean; children?: ReactNode }) {
  return (
    <p className={`mz-body mz-live mz-pos-status${warn ? " mz-pos-status--warn" : ""}`} role="status" aria-live="polite">{children}</p>
  );
}

/** Everything that sells (the search and the cards): switched off together when selling stopped (M7). */
export function PosSellArea({ disabled, children }: { disabled: boolean; children: ReactNode }) {
  return <fieldset className="mz-pos-sell" disabled={disabled}>{children}</fieldset>;
}

/**
 * The notices that do not stop selling (M8): as banners from a tablet up; on a phone they are hidden here and PosNoticeButton (in the bar)
 * opens them in a sheet, so the search stays at the top of the screen.
 */
export function PosNotices({ children }: { children: ReactNode }) {
  return <div className="mz-pos-notices">{children}</div>;
}

/** The bar's «تنبيه (n)»: shown on a phone only (see PosNotices). */
export function PosNoticeButton({ children }: { children: ReactNode }) {
  return <span className="mz-pos-notices-btn">{children}</span>;
}
