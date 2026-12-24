"use client";

import { useEffect, useLayoutEffect, useRef, useState } from "react";
import type { MouseEvent, ReactNode } from "react";
import { Icon } from "./Icon";
import { useHeightVar } from "./PosCatalog";

// The till's cart for touch (feat/pos-manual-entry): each line with − / quantity / + around an editable number, a delete button, the
// price a line needs typed, the selected line (the line discount) and the newest line scrolled into view and briefly marked. The undo
// after a removal and the phone's bottom bar. Texts come in as props (i18n); the quantities and prices are the caller's (src/pos).

/** How a button was pressed: the keyboard (a click with no pointer: detail 0) or a pointer. */
export type Via = "keyboard" | "pointer";
const viaOf = (e: MouseEvent): Via => (e.detail === 0 ? "keyboard" : "pointer");

export type PosLineView = {
  id: string;
  name: string;
  /** «5,000.00 × 2» */
  detail: string;
  total: string;
  /** «خصم 10%» when the line has one */
  discount?: string | null;
  /** the quantity as typed in the field */
  qty: string;
  /** the unit allows a fraction (the decimal keypad) */
  decimal: boolean;
  labels: { qty: string; minus: string; plus: string; remove: string };
  /** the device holds no price: the cashier types one (label = the field's accessible name) */
  needsPrice?: { label: string } | null;
  /** a weighed item added from a card: its weight is typed in the quantity field, shown empty and marked until then (review M2) */
  needsWeight?: { hint: string } | null;
  /** a refused quantity or price, shown under the line */
  error?: string | null;
  /** something to know about the line that does not stop it (T009: below the lowest price); an error is shown in its place */
  warn?: string | null;
  /** the line's own discount (M2): shown on the selected line only; label = the button's accessible name */
  discountAction?: { label: string } | null;
};

/** The cart's heading row: its title, the counts and an action (empty the cart). */
export function PosCartHead({ title, count, action }: { title: string; count?: string; action?: ReactNode }) {
  // its height keeps a scrolled-to line out from under it while it stays at the top of the cart pane (the pane's scroll padding)
  const ref = useHeightVar<HTMLDivElement>("--mz-pos-head-h");
  return (
    <div ref={ref} className="mz-pos-cart__head">
      <h2 className="mz-pos-cart__title"><Icon name="cart" />{title}</h2>
      {count ? <span className="mz-pos-cart__count">{count}</span> : null}
      {action ? <span className="mz-pos-cart__action">{action}</span> : null}
    </div>
  );
}

export function PosCartLines({ label, lines, selectedId, flashId, empty, onSelect, onStep, onQty, onPrice, onRemove, onDiscount }: {
  label: string;
  lines: PosLineView[];
  selectedId: string | null;
  /** the line just added or changed: scrolled into view and briefly marked */
  flashId: string | null;
  empty: ReactNode;
  onSelect: (id: string) => void;
  /** via: "keyboard" (Enter / Space on the button) or "pointer" (a tap or a click): the till gives a mouse user's focus back to the scan field */
  onStep: (id: string, delta: 1 | -1, via: Via) => void;
  /** viaEnter: the cashier pressed Enter in the field (the till may give the focus back to the scan field) */
  onQty: (id: string, raw: string, viaEnter: boolean) => void;
  onPrice: (id: string, raw: string) => void;
  onRemove: (id: string, via: Via) => void;
  /** the selected line's «خصم» (its discountAction) */
  onDiscount?: (id: string) => void;
}) {
  const items = useRef(new Map<string, HTMLLIElement>());
  const list = useRef<HTMLUListElement>(null);
  useEffect(() => {
    if (!flashId) return;
    const el = items.current.get(flashId);
    // the cart pane scrolls (a tablet and up), the lines with it between its pinned head and foot (pos-compact-cart)
    const box = list.current?.closest<HTMLElement>(".mz-pos__side") ?? list.current;
    if (!el || !box) return;
    // only inside the pane when the pane scrolls itself: never the page (on a phone the cart is below the products, and scrolling there
    // on every tap would take the cashier away from the cards)
    const style = getComputedStyle(box);
    if (!/(auto|scroll)/.test(style.overflowY) || box.scrollHeight <= box.clientHeight) return;
    const r = el.getBoundingClientRect();
    const c = box.getBoundingClientRect();
    // the part of the pane the sticky head and foot leave open (its scroll padding is their heights)
    const top = c.top + (parseFloat(style.scrollPaddingTop) || 0);
    const bottom = c.bottom - (parseFloat(style.scrollPaddingBottom) || 0);
    const by = r.top < top ? r.top - top : r.bottom > bottom ? r.bottom - bottom : 0;
    if (by === 0) return;
    const reduce = window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;
    box.scrollBy({ top: by, behavior: reduce ? "auto" : "smooth" });
  }, [flashId, lines.length]);

  if (lines.length === 0) return <p className="mz-pos-cart__empty">{empty}</p>;
  return (
    <ul ref={list} className="mz-pos-lines" aria-label={label}>
      {lines.map((l) => {
        const selected = l.id === selectedId;
        const errId = `pos-line-err-${l.id}`;
        // the refusal wins; otherwise a line waiting for its weight says so in the same place
        const note = l.error ?? l.needsWeight?.hint ?? null;
        const cls = ["mz-pos-line", selected ? "mz-pos-line--selected" : "", l.id === flashId ? "mz-pos-line--flash" : "", l.error ? "mz-pos-line--bad" : ""]
          .filter(Boolean).join(" ");
        return (
          <li key={l.id} className={cls} ref={(el) => { if (el) items.current.set(l.id, el); else items.current.delete(l.id); }}>
            {/* picks the line the discount (F4) applies to: its name is what it shows; the selected one is the current line */}
            <button type="button" className="mz-pos-line__pick" aria-current={selected ? "true" : undefined} onClick={() => onSelect(l.id)}>
              <span className="mz-pos-line__name">{l.name}</span>
              <span className="mz-pos-line__detail" dir="ltr">{l.detail}</span>
              {l.discount ? <span className="mz-pos-line__discount">{l.discount}</span> : null}
            </button>
            <span className="mz-pos-line__total" dir="ltr">{l.total}</span>
            <div className="mz-pos-line__controls">
              <div className="mz-pos-stepper">
                <button type="button" className="mz-pos-stepper__btn" aria-label={l.labels.minus} onClick={(e) => onStep(l.id, -1, viaOf(e))}>
                  <Icon name="minus" />
                </button>
                <input
                  key={`${l.id}:${l.qty}:${l.needsWeight ? "w" : ""}`}
                  id={`pos-qty-${l.id}`}
                  className="mz-pos-stepper__input"
                  aria-label={l.labels.qty}
                  aria-invalid={l.error || l.needsWeight ? true : undefined}
                  aria-describedby={note ? errId : undefined}
                  defaultValue={l.needsWeight ? "" : l.qty}
                  inputMode={l.decimal ? "decimal" : "numeric"}
                  dir="ltr"
                  autoComplete="off"
                  onFocus={(e) => { onSelect(l.id); e.currentTarget.select(); }}
                  onBlur={(e) => onQty(l.id, e.currentTarget.value, false)}
                  onKeyDown={(e) => {
                    if (e.key !== "Enter") return;
                    e.preventDefault();
                    onQty(l.id, e.currentTarget.value, true);
                  }}
                />
                <button type="button" className="mz-pos-stepper__btn" aria-label={l.labels.plus} onClick={(e) => onStep(l.id, 1, viaOf(e))}>
                  <Icon name="plus" />
                </button>
              </div>
              {l.needsPrice ? (
                <input
                  id={`pos-price-${l.id}`}
                  className="mz-pos-line__price"
                  aria-label={l.needsPrice.label}
                  placeholder={l.needsPrice.label}
                  aria-invalid
                  inputMode="decimal"
                  dir="ltr"
                  autoComplete="off"
                  onBlur={(e) => onPrice(l.id, e.currentTarget.value)}
                  onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); onPrice(l.id, e.currentTarget.value); } }}
                />
              ) : null}
              {selected && l.discountAction && onDiscount ? (
                <button type="button" className="mz-pos-line__tool" aria-label={l.discountAction.label} title={l.discountAction.label}
                  onClick={() => onDiscount(l.id)}>
                  <Icon name="percent" />
                </button>
              ) : null}
              <button type="button" className="mz-pos-line__remove" aria-label={l.labels.remove} title={l.labels.remove} onClick={(e) => onRemove(l.id, viaOf(e))}>
                <Icon name="trash" />
              </button>
            </div>
            {note ? <p id={errId} className="mz-pos-line__error">{note}</p>
              : l.warn ? <p className="mz-pos-line__error mz-pos-line__error--warn" data-testid="pos-line-warn">{l.warn}</p> : null}
          </li>
        );
      })}
    </ul>
  );
}

/**
 * The cart's foot (pos-compact-cart): the amount due, the actions and «الدفع», pinned to the bottom of the cart pane from a tablet up while
 * the lines, the held invoices and the drawer scroll above it. Its height is measured: the pane's bottom scroll padding.
 */
export function PosCartFoot({ children }: { children: ReactNode }) {
  const ref = useHeightVar<HTMLDivElement>("--mz-pos-foot-h");
  return <div ref={ref} className="mz-pos-foot">{children}</div>;
}

/** «الدفع» and the amount due side by side as one block: the total keeps its own output (not inside the button's name). */
export function PosPayBar({ children }: { children: ReactNode }) {
  return <div className="mz-pos-paybar">{children}</div>;
}

/**
 * «حُذف أرز — تراجع»: shown for `ms` after a removal, then onExpire; the time stops while the pointer is over it or its button has the focus.
 * The button puts the line back. Not a live region (the till announces). Mount it once per removal (a key): each removal has its full time.
 */
export function PosUndo({ text, actionLabel, onAction, focus, ms, onExpire, onFocusGone }: {
  text: string; actionLabel: string; onAction: () => void;
  /** take the focus when shown (the line was removed from the keyboard: its button is gone, the undo is the next thing to reach) */
  focus?: boolean;
  ms: number;
  onExpire: () => void;
  /** it goes away (expired, or the cart changed) while its button has the focus: the caller puts the focus somewhere useful */
  onFocusGone?: () => void;
}) {
  const btn = useRef<HTMLButtonElement>(null);
  const [hover, setHover] = useState(false);
  const [focused, setFocused] = useState(false);
  const hasFocus = useRef(false);
  const left = useRef(ms);
  const cb = useRef({ onExpire, onFocusGone });
  useLayoutEffect(() => {
    cb.current = { onExpire, onFocusGone };
  });
  const paused = hover || focused;

  useEffect(() => {
    if (focus) btn.current?.focus();
  }, [focus]);
  useEffect(() => {
    if (paused) return;
    const start = Date.now();
    const timer = setTimeout(() => cb.current.onExpire(), left.current);
    return () => {
      clearTimeout(timer);
      left.current = Math.max(0, left.current - (Date.now() - start));
    };
  }, [paused]);
  useEffect(() => {
    const el = btn.current;
    return () => {
      // after the commit: only when the button really left the page with the focus on it (not React's development re-mount)
      setTimeout(() => {
        if (hasFocus.current && el && !el.isConnected) cb.current.onFocusGone?.();
      }, 0);
    };
  }, []);

  return (
    <div className="mz-pos-undo" onMouseEnter={() => setHover(true)} onMouseLeave={() => setHover(false)}>
      <span className="mz-pos-undo__text">{text}</span>
      <button ref={btn} type="button" className="mz-pos-undo__btn" onClick={onAction}
        onFocus={() => { hasFocus.current = true; setFocused(true); }}
        onBlur={(e) => { if (e.currentTarget.isConnected) { hasFocus.current = false; setFocused(false); } }}>
        <Icon name="undo" size="sm" flip />
        {actionLabel}
      </button>
    </div>
  );
}

/**
 * The phone's bottom bar: the amount due, the counts, a jump to the cart and the pay button. Hidden from a tablet up. Its height is
 * measured (safe-area padding included) and kept as the page's bottom padding, so the last controls of the cart never hide behind it.
 */
export function PosMobileBar({ totalLabel, total, count, cartLabel, onCart, payLabel, onPay, payDisabled, held }: {
  totalLabel: string; total: string;
  /** the cart's counts; none when the cart is empty */
  count?: string;
  cartLabel: string; onCart: () => void; payLabel: string; onPay: () => void; payDisabled: boolean;
  /** the held invoices on the device (M3): a badge that jumps to their list; none when there are none */
  held?: { label: string; onClick: () => void } | null;
}) {
  const ref = useHeightVar<HTMLDivElement>("--mz-pos-mbar-h");
  return (
    <div ref={ref} className="mz-pos-mbar">
      <span className="mz-pos-mbar__sum">
        <span className="mz-pos-mbar__label">{totalLabel}</span>
        {/* a plain number, not a live region: the till's status line announces the changes */}
        <span className="mz-pos-mbar__total" dir="ltr">{total}</span>
        {count ? <span className="mz-pos-mbar__count">{count}</span> : null}
      </span>
      {held ? <button type="button" className="mz-pos-mbar__held" onClick={held.onClick}><Icon name="clock" size="sm" />{held.label}</button> : null}
      <button type="button" className="mz-pos-mbar__cart" onClick={onCart}><Icon name="cart" size="sm" />{cartLabel}</button>
      <button type="button" className="mz-pos-mbar__pay" onClick={onPay} disabled={payDisabled}>{payLabel}</button>
    </div>
  );
}
