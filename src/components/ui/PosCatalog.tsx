"use client";

import { memo, useCallback, useEffect, useImperativeHandle, useLayoutEffect, useRef, useState } from "react";
import type { KeyboardEvent, MutableRefObject, ReactNode, Ref } from "react";
import { Icon } from "./Icon";
import { Thumb } from "./Thumb";

// The till's product browser (feat/pos-manual-entry): filter chips and a grid of product cards a cashier taps, clicks or reaches with
// the arrow keys, for a shop with no barcode scanner. Texts come in as props (i18n); the rules (which cards, prices) live in src/pos.

/**
 * Sets a length on the till's root (.mz-pos) from an element's height while it changes: the sticky tools' height (the cards' scroll
 * margin, so a focused card is never under them) and the phone bar's (the page's bottom padding, so nothing hides behind it).
 */
export function useHeightVar<T extends HTMLElement>(name: string): Ref<T> {
  const ref = useRef<T>(null);
  useEffect(() => {
    const el = ref.current;
    const root = el?.closest<HTMLElement>(".mz-pos");
    if (!el || !root || typeof ResizeObserver === "undefined") return;
    const set = () => root.style.setProperty(name, `${Math.ceil(el.getBoundingClientRect().height)}px`);
    set();
    const ro = new ResizeObserver(set);
    ro.observe(el);
    return () => {
      ro.disconnect();
      root.style.removeProperty(name);
    };
  }, [name]);
  return ref;
}

/** The search field and the chips, kept at the top while the cards scroll. */
export function PosTools({ children }: { children: ReactNode }) {
  const ref = useHeightVar<HTMLDivElement>("--mz-pos-tools-h");
  return <div ref={ref} className="mz-pos-tools">{children}</div>;
}

/** «الكل», «المفضلة» and one chip per category: toggle buttons, one pressed; the row scrolls sideways on a narrow screen. */
export function PosChips({ label, items, active, onSelect }: {
  label: string;
  items: { id: string; label: string; icon?: "star" }[];
  active: string;
  onSelect: (id: string) => void;
}) {
  return (
    <div className="mz-pos-chips" role="group" aria-label={label}>
      {items.map((c) => (
        <button key={c.id} type="button" className="mz-pos-chip" aria-pressed={c.id === active} onClick={() => onSelect(c.id)}>
          {c.icon ? <Icon name={c.icon} size="sm" /> : null}
          {c.label}
        </button>
      ))}
    </div>
  );
}

export type PosCardView = {
  key: string;
  name: string;
  code: string;
  /** T009: which small picture the card shows (path, a key of the grid's `pictures`; null = a placeholder); null = this company's cards have none */
  picture?: { path: string | null } | null;
  /** the price as the till formats it; null = the device holds none (the line will ask for one) */
  price: string | null;
  /** the unit when it is not the base unit (a carton) */
  unit?: string | null;
  /** quiet marks, e.g. «بالوزن» / «خدمة» */
  marks?: { icon: "scale" | "clock" | "alert"; text: string }[];
  /** «نفد من المخزون» (a hint: the sale is not blocked) */
  stockHint?: string | null;
  /** the quantity already in the cart: shown as a badge; label = its accessible text («في السلة: 3») */
  inCart?: { value: string; label: string } | null;
  /** the item has more than one unit: a small button opens the unit choice */
  units?: { label: string } | null;
};

export type PosGridHandle = { focusFirst: () => void };
type Via = "keyboard" | "mouse" | "touch";

const NO_PICTURES: Readonly<Record<string, string>> = {};
const sameView = (a: PosCardView, b: PosCardView) =>
  a.key === b.key && a.name === b.name && a.code === b.code && a.price === b.price && (a.unit ?? null) === (b.unit ?? null)
  && !!a.picture === !!b.picture && a.picture?.path === b.picture?.path
  && (a.stockHint ?? null) === (b.stockHint ?? null) && a.inCart?.value === b.inCart?.value && a.inCart?.label === b.inCart?.label
  && a.units?.label === b.units?.label && (a.marks ?? []).map((m) => m.text).join("|") === (b.marks ?? []).map((m) => m.text).join("|");

type CardProps = {
  view: PosCardView;
  /** the picture's address, apart from the view: one that arrives draws its own card again and no other */
  src: string | null;
  index: number;
  tabbable: boolean;
  priceMissing: string;
  withUnits: boolean;
  register: (index: number, el: HTMLButtonElement | null) => void;
  pointer: MutableRefObject<"mouse" | "touch">;
  onAdd: (key: string, via: Via) => void;
  onUnits: (key: string) => void;
  onFocusAt: (index: number) => void;
};

/** true = the card on screen is still right: React leaves it alone */
export const sameCard = (a: CardProps, b: CardProps): boolean => a.index === b.index && a.src === b.src && a.tabbable === b.tabbable && a.priceMissing === b.priceMissing && a.withUnits === b.withUnits
  && a.register === b.register && a.onAdd === b.onAdd && a.onUnits === b.onUnits && a.onFocusAt === b.onFocusAt && sameView(a.view, b.view);

/** One card: drawn again only when what it shows changed (a large catalogue re-renders a handful of cards per tap, not all of them). */
const PosCard = memo(function PosCard({ view: c, src, index, tabbable, priceMissing, withUnits, register, pointer, onAdd, onUnits, onFocusAt }: CardProps) {
  const units = c.units && withUnits ? c.units : null;
  return (
    <div className={`mz-pos-card${c.inCart ? " mz-pos-card--in" : ""}${units ? " mz-pos-card--units" : ""}`}>
      <button
        ref={(el) => register(index, el)}
        type="button"
        className="mz-pos-card__add"
        data-index={index}
        tabIndex={tabbable ? 0 : -1}
        onFocus={() => onFocusAt(index)}
        onClick={(e) => onAdd(c.key, e.detail === 0 ? "keyboard" : pointer.current)}
      >
        {c.picture ? <span className="mz-pos-card__pic"><Thumb src={src} size="md" testId="pos-card-picture" /></span> : null}
        <span className="mz-pos-card__name">{c.name}</span>
        <span className="mz-pos-card__meta">
          <span className="mz-pos-card__code" dir="ltr">{c.code}</span>
          {c.unit ? <span className="mz-pos-card__unit">{c.unit}</span> : null}
        </span>
        {c.marks && c.marks.length > 0 ? (
          <span className="mz-pos-card__marks">
            {c.marks.map((m) => <span key={m.text} className="mz-pos-card__mark"><Icon name={m.icon} size="sm" />{m.text}</span>)}
          </span>
        ) : null}
        {c.stockHint ? <span className="mz-pos-card__stock"><Icon name="alert" size="sm" />{c.stockHint}</span> : null}
        <span className={`mz-pos-card__price${c.price === null ? " mz-pos-card__price--none" : ""}`} dir={c.price === null ? undefined : "ltr"}>
          {c.price ?? priceMissing}
        </span>
        {c.inCart ? (
          <span className="mz-pos-card__badge">
            <span aria-hidden="true" dir="ltr">{c.inCart.value}</span>
            <span className="mz-sr">{c.inCart.label}</span>
          </span>
        ) : null}
      </button>
      {units ? (
        <button type="button" className="mz-pos-card__units" aria-label={units.label} title={units.label}
          tabIndex={tabbable ? 0 : -1} onClick={() => onUnits(c.key)}>
          <Icon name="layers" size="sm" />
        </button>
      ) : null}
    </div>
  );
}, sameCard);

/**
 * The product cards. A tap / click / Enter adds one; again adds one more. The arrow keys move between cards (in reading direction:
 * ArrowLeft is "next" in Arabic), Home / End go to the first / last; one card is in the Tab order (roving tabindex), and the unit button of
 * that card follows it. `handle.focusFirst()` puts the focus on the first card (ArrowDown from the search field).
 */
export function PosProductGrid({ label, cards, pictures = NO_PICTURES, onAdd, onUnits, priceMissing, empty, handle }: {
  label: string;
  cards: PosCardView[];
  /** T009: the addresses of the pictures at hand, by path */
  pictures?: Readonly<Record<string, string>>;
  /** via: how the card was pressed (the till gives a mouse user's focus back to the scan field, never a touch or keyboard user's) */
  onAdd: (key: string, via: Via) => void;
  onUnits?: (key: string) => void;
  /** the text in place of a price the device does not hold */
  priceMissing: string;
  /** shown instead of the grid when no card matches (a sentence and maybe a button) */
  empty?: ReactNode;
  handle?: Ref<PosGridHandle>;
}) {
  const [active, setActive] = useState(0);
  const refs = useRef<(HTMLButtonElement | null)[]>([]);
  const pointer = useRef<"mouse" | "touch">("mouse");
  const current = Math.min(active, Math.max(cards.length - 1, 0));
  // the callbacks the cards get never change (memoised cards); they call the latest props
  const latest = useRef({ onAdd, onUnits, count: cards.length });
  useLayoutEffect(() => {
    latest.current = { onAdd, onUnits, count: cards.length };
  });
  const add = useCallback((key: string, via: Via) => latest.current.onAdd(key, via), []);
  const units = useCallback((key: string) => latest.current.onUnits?.(key), []);
  const register = useCallback((i: number, el: HTMLButtonElement | null) => { refs.current[i] = el; }, []);

  const focusAt = useCallback((i: number) => {
    const n = Math.max(0, Math.min(latest.current.count - 1, i));
    setActive(n);
    refs.current[n]?.focus();
  }, []);
  useImperativeHandle(handle, () => ({ focusFirst: () => focusAt(0) }), [focusAt]);

  /** cards per row, read from the layout (the grid is responsive) */
  const perRow = () => {
    const els = refs.current.slice(0, cards.length).filter(Boolean) as HTMLButtonElement[];
    if (els.length === 0) return 1;
    const top = els[0].getBoundingClientRect().top;
    const n = els.findIndex((e) => Math.abs(e.getBoundingClientRect().top - top) > 4);
    return n <= 0 ? els.length : n;
  };

  function onKeyDown(e: KeyboardEvent<HTMLDivElement>) {
    if (!(e.target instanceof HTMLElement) || !e.target.classList.contains("mz-pos-card__add")) return;
    const rtl = getComputedStyle(e.currentTarget).direction === "rtl";
    const i = Number(e.target.dataset.index ?? 0);
    const next: Record<string, number> = {
      ArrowRight: rtl ? i - 1 : i + 1,
      ArrowLeft: rtl ? i + 1 : i - 1,
      ArrowDown: i + perRow(),
      ArrowUp: i - perRow(),
      Home: 0,
      End: cards.length - 1,
    };
    if (!(e.key in next)) return;
    e.preventDefault();
    focusAt(next[e.key]);
  }

  if (cards.length === 0) return <div className="mz-pos-grid__empty">{empty}</div>;
  return (
    // the keys are handled on the cards' own buttons (their events bubble here); the container itself takes no focus
    // eslint-disable-next-line jsx-a11y/no-noninteractive-element-interactions
    <div className="mz-pos-grid" role="group" aria-label={label} onKeyDown={onKeyDown}
      onPointerDown={(e) => { pointer.current = e.pointerType === "mouse" ? "mouse" : "touch"; }}>
      {cards.map((c, i) => (
        <PosCard key={c.key} view={c} src={(c.picture?.path && pictures[c.picture.path]) || null} index={i} tabbable={i === current} priceMissing={priceMissing} withUnits={!!onUnits}
          register={register} pointer={pointer} onAdd={add} onUnits={units} onFocusAt={setActive} />
      ))}
    </div>
  );
}
