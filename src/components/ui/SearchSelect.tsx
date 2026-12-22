"use client";

import { memo, useCallback, useEffect, useId, useLayoutEffect, useMemo, useRef, useState } from "react";
import type { CSSProperties, KeyboardEvent } from "react";
import { Icon } from "./Icon";
import type { SelectOption } from "./search-select-model";

export type { SelectOption } from "./search-select-model";

/** The sentences SearchSelect shows: useUiMessages().select. */
export type SelectMessages = {
  /** No option matches the typed text. */
  empty: string;
  /** Announced when the list opens or the results change. */
  count: (count: number) => string;
  /** Under a cut list: `hidden` more options match, type more to narrow. */
  more: (hidden: number) => string;
  /** Name of the button that empties an optional field. */
  clear: string;
  /** Under the field when the list's code could not be fetched (the choice did not change). */
  loadFailed: string;
  /** The button beside loadFailed that fetches it again. */
  retry: string;
};

export type SearchSelectProps = Props;

type Props = {
  label: string;
  options: readonly SelectOption[];
  messages: SelectMessages;
  /** Controlled value ("" = nothing chosen). Leave out and use defaultValue for a plain form field. */
  value?: string;
  defaultValue?: string;
  onChange?: (value: string) => void;
  /** The option already shown was picked again (no change): a field that follows a default takes it as the person's choice. */
  onSame?: (value: string) => void;
  /** Adds a hidden input with this name, so the choice is sent with the form (server actions, FormData). */
  name?: string;
  required?: boolean;
  /** Shown while nothing is chosen ("اختر الحساب", "كل المخازن"). */
  placeholder?: string;
  /** An optional field gets a button that empties it (also when the placeholder means "all"). */
  clearable?: boolean;
  hint?: string;
  error?: string;
  disabled?: boolean;
  /** The label is read by screen readers only (a field inside a table cell, whose column header shows it). */
  labelHidden?: boolean;
  /** Most options drawn at once; the rest are reached by typing. */
  limit?: number;
  /**
   * A field in an editable table's cell: the arrow takes 24px instead of 40px, so a short value (a code) keeps the room a plain
   * select gave it in the narrowest grid. For a field without a clear button or a code chip.
   */
  compact?: boolean;
  /** Forces the list open (tests and previews). */
  open?: boolean;
};

// The matching, keyboard model and open list are fetched on first focus or touch (search-select-engine.tsx), once for every field
// of the page; a failed fetch is forgotten, so the next focus tries again.
type Engine = typeof import("./search-select-engine");
let engineLoaded: Engine | null = null;
let engineLoading: Promise<Engine> | null = null;
function loadEngine(): Promise<Engine> {
  return (engineLoading ??= import("./search-select-engine").then((m) => (engineLoaded = m), (e: unknown) => {
    engineLoading = null;
    throw e;
  }));
}

// Fetched once per page while the browser is idle after the first field appears, so it is there before the first focus.
let prefetch: Promise<Engine> | null = null;
function prefetchEngine(): Promise<Engine> {
  return (prefetch ??= new Promise<void>((done) => {
    const w = window as Window & { requestIdleCallback?: (cb: () => void, o?: { timeout: number }) => number };
    if (w.requestIdleCallback) w.requestIdleCallback(() => done(), { timeout: 2000 });
    else setTimeout(done, 200);
  }).then(loadEngine).catch((e: unknown) => {
    prefetch = null; // a failed fetch is tried again by the next field or the next focus
    throw e;
  }));
}

/** At most this many options on a touch screen: the list opens without the phone's keyboard covering it (a short list needs no typing). */
const TAP_ONLY = 7;

/**
 * A select whose list can be searched: for lists that grow (accounts, customers, warehouses, categories) where a native
 * <select> becomes a long scroll. The field shows the chosen option; typing filters the list (Arabic spellings folded, every
 * word must match, codes searched too) and highlights the first match, which Enter or Tab takes; arrows, Home/End, PageUp/PageDown
 * and Escape work as in the ARIA combobox pattern. Enter never submits the form from this field: on a closed field it opens the list.
 * The list floats over the page (position: fixed, at least 280px wide, anchored to the field's start side), so a table cell or a
 * dialog with overflow does not cut it, and it is drawn only while open. It holds no sentence of its own: `messages` =
 * useUiMessages().select.
 */
export const SearchSelect = memo(function SearchSelect({
  label, options, messages, value, defaultValue = "", onChange, onSame, name, required, placeholder, clearable, hint, error, disabled,
  labelHidden, limit = 80, compact, open: forcedOpen,
}: Props) {
  const id = useId();
  const listId = `${id}-list`;
  const noteId = `${id}-note`;
  const codeId = `${id}-code`;
  const [own, setOwn] = useState(defaultValue);
  const selected = value ?? own;
  const chosen = options.find((o) => o.value === selected);

  const [engine, setEngine] = useState<Engine | null>(engineLoaded);
  // the code could not be fetched after the person used the field: a message and a retry, never a dead field
  const [loadFailed, setLoadFailed] = useState(false);
  const want = useCallback(() => {
    if (engine) return;
    loadEngine().then((m) => { setLoadFailed(false); setEngine(m); }, () => setLoadFailed(true));
  }, [engine]);
  useEffect(() => { if (forcedOpen) want(); }, [forcedOpen, want]);
  // prefetched in idle time; a failure here is silent (the person has not touched the field yet)
  useEffect(() => {
    if (engine) return;
    let live = true;
    prefetchEngine().then((m) => { if (live) setEngine(m); }, () => {});
    return () => { live = false; };
  }, [engine]);

  const [openState, setOpen] = useState(false);
  const open = (forcedOpen ?? openState) && engine !== null;
  const [query, setQuery] = useState<string | null>(null); // null: the field shows the chosen label
  const view = useMemo(() => (open && engine ? engine.visibleOptions(options, query ?? "", limit) : null), [open, engine, options, query, limit]);
  const shown = view?.shown ?? [];
  const [active, setActive] = useState(-1);
  // text typed and left (Tab, a click elsewhere) before the code arrived: it is kept and chosen from once the code is here
  const [pending, setPending] = useState(false);

  // a short list on a touch screen opens without the keyboard (inputMode none); typing is still possible on a hardware keyboard
  const [coarse, setCoarse] = useState(false);
  useEffect(() => {
    const mq = window.matchMedia?.("(pointer: coarse)");
    if (!mq) return;
    const update = () => setCoarse(mq.matches);
    update();
    mq.addEventListener?.("change", update);
    return () => mq.removeEventListener?.("change", update);
  }, []);
  const tapOnly = coarse && options.length <= TAP_ONLY;

  const boxRef = useRef<HTMLInputElement>(null);
  const listRef = useRef<HTMLDivElement>(null);
  const [place, setPlace] = useState<CSSProperties>({});

  // the list sits under the field, or above it when there is more room there; at least 280px wide (a table cell is narrow), kept in
  // the window and anchored to the field's start side (its right edge in Arabic); it follows the field while the page scrolls
  const measure = useCallback(() => {
    const field = boxRef.current;
    if (!field) return;
    const r = field.getBoundingClientRect();
    const viewW = document.documentElement.clientWidth || window.innerWidth;
    const viewH = window.visualViewport?.height ?? window.innerHeight;
    const below = viewH - r.bottom - 8;
    const above = r.top - 8;
    const up = below < 220 && above > below;
    const room = Math.max(120, Math.min(320, up ? above : below));
    const width = Math.min(Math.max(r.width, 280), viewW - 16);
    const rtl = getComputedStyle(field).direction === "rtl";
    const x = rtl
      ? { right: Math.max(8, Math.min(viewW - r.right, viewW - width - 8)) }
      : { left: Math.max(8, Math.min(r.left, viewW - width - 8)) };
    setPlace({
      position: "fixed", width, maxHeight: room, ...x,
      ...(up ? { bottom: window.innerHeight - r.top + 4 } : { top: r.bottom + 4 }),
    });
  }, []);

  useLayoutEffect(() => {
    if (!open) return;
    measure();
    window.addEventListener("scroll", measure, true);
    window.addEventListener("resize", measure);
    window.visualViewport?.addEventListener("resize", measure);
    return () => {
      window.removeEventListener("scroll", measure, true);
      window.removeEventListener("resize", measure);
      window.visualViewport?.removeEventListener("resize", measure);
    };
  }, [open, measure]);

  // keep the highlighted option in view
  useEffect(() => {
    if (!open || active < 0) return;
    listRef.current?.querySelector<HTMLElement>(`#${CSS.escape(`${id}-o${active}`)}`)?.scrollIntoView({ block: "nearest" });
  }, [open, active, id]);

  useEffect(() => {
    if (!engine || query === null) return;
    if (pending) {
      const o = engine.typedChoice(options, query, limit);
      setPending(false);
      if (o) choose(o);
      else close();
    } else if (document.activeElement === boxRef.current) {
      // the code arrived while the person types: the first match is highlighted, as it would have been
      setActive(engine.typedActive(engine.visibleOptions(options, query, limit).shown, query));
    }
    // only the engine's arrival (or a pending text) runs this: a keystroke sets `active` itself
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [engine, pending]);
  // the code failed while text was pending: the old choice stays, and the message says so
  useEffect(() => {
    if (loadFailed && pending) { setPending(false); close(); }
  }, [loadFailed, pending]);

  function onBlur() {
    if (!engine && query !== null) {
      // keep the typed text until the code can say what it chooses
      setOpen(false);
      setPending(true);
      want();
      return;
    }
    close();
  }
  function retry() {
    setLoadFailed(false);
    want();
    boxRef.current?.focus();
  }

  function openList(at?: number) {
    want();
    setOpen(true);
    if (at !== undefined && at >= 0) { setActive(at); return; }
    // the chosen option is highlighted when the list opens
    setActive(engine ? engine.visibleOptions(options, "", limit).shown.findIndex((o) => o.value === selected) : -1);
  }
  function close() {
    setOpen(false);
    setQuery(null);
    setActive(-1);
  }
  function choose(o: SelectOption) {
    if (o.disabled) return;
    if (value === undefined) setOwn(o.value);
    (o.value !== selected ? onChange : onSame)?.(o.value);
    close();
  }
  function clear() {
    if (value === undefined) setOwn("");
    if (selected !== "") onChange?.("");
    close();
    boxRef.current?.focus();
  }
  function type(text: string) {
    want();
    setPending(false);
    setQuery(text);
    setOpen(true);
    // the first match is highlighted as you type, so Enter or Tab takes it
    setActive(engine ? engine.typedActive(engine.visibleOptions(options, text, limit).shown, text) : -1);
  }

  function onKeyDown(e: KeyboardEvent<HTMLInputElement>) {
    if (!engine) {
      // before the list's code has arrived: the keys that open it still open it, and Enter never submits
      if (e.key === "Enter" || e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); openList(); }
      return;
    }
    const { action, prevent } = engine.selectKey(e.key, e.altKey, { open, active, options: shown });
    if (prevent) e.preventDefault();
    // an open list keeps Escape to itself: a dialog around the field stays open
    if (e.key === "Escape" && open) e.stopPropagation();
    if (action.type === "open") openList(action.active);
    else if (action.type === "move") setActive(action.active);
    else if (action.type === "pick") { const o = shown[action.index]; if (o) choose(o); }
    else if (action.type === "close") close();
  }

  const status = !open || !view ? "" : view.total === 0 ? messages.empty : messages.count(view.total);
  const note = error ?? hint;
  const showClear = clearable && !required && selected !== "" && !disabled;
  const showCode = Boolean(chosen?.hint) && query === null;
  const describedBy = [note ? noteId : "", showCode ? codeId : ""].filter(Boolean).join(" ") || undefined;

  return (
    <div className={`mz-field mz-select${error ? " mz-field--error" : ""}${open ? " is-open" : ""}${showClear ? " mz-select--clear" : ""}${showCode ? " mz-select--code" : ""}${compact ? " mz-select--compact" : ""}`}>
      <label htmlFor={id} className={labelHidden ? "mz-sr" : "mz-field__label"}>{label}</label>
      <div className="mz-select__box">
        <input
          ref={boxRef} id={id} className="mz-field__input mz-select__input" type="text" role="combobox" autoComplete="off"
          spellCheck={false} aria-autocomplete="list" aria-expanded={open} aria-controls={open ? listId : undefined} aria-haspopup="listbox"
          aria-activedescendant={open && active >= 0 ? `${id}-o${active}` : undefined}
          aria-required={required || undefined} aria-invalid={error ? true : undefined} aria-describedby={describedBy}
          inputMode={tapOnly ? "none" : undefined}
          disabled={disabled} placeholder={placeholder}
          value={query ?? chosen?.label ?? ""}
          onChange={(e) => type(e.target.value)}
          onFocus={(e) => { want(); e.currentTarget.select(); }}
          onPointerDown={want}
          onClick={() => { if (!open) openList(); }}
          onBlur={onBlur}
          onKeyDown={onKeyDown}
        />
        {showCode ? <span id={codeId} className="mz-select__code"><span className="mz-code" dir="ltr">{chosen?.hint}</span></span> : null}
        {showClear ? (
          <button type="button" className="mz-select__btn" aria-label={`${messages.clear} — ${label}`} onMouseDown={(e) => e.preventDefault()} onClick={clear}>
            <Icon name="close" size="sm" />
          </button>
        ) : null}
        <button type="button" className="mz-select__btn mz-select__toggle" tabIndex={-1} aria-hidden="true" disabled={disabled}
          onMouseDown={(e) => { e.preventDefault(); if (open) close(); else { boxRef.current?.focus(); openList(); } }}>
          <Icon name="chevronDown" size="sm" />
        </button>
      </div>
      {name ? <input type="hidden" name={name} value={selected} /> : null}
      <p className="mz-sr" role="status" aria-live="polite">{status}</p>
      {open && engine && view ? (
        <div ref={listRef} className="mz-select__pop" style={place}>
          <engine.SearchSelectList id={id} label={label} groups={view.groups} total={view.total} active={active} selected={selected}
            messages={messages} onChoose={choose} onActive={setActive} />
        </div>
      ) : null}
      {note ? <span id={noteId} className="mz-field__hint" role={error ? "alert" : undefined}>{note}</span> : null}
      {loadFailed ? (
        <span className="mz-field__hint mz-select__failed" role="alert">
          {messages.loadFailed}{" "}
          <button type="button" className="mz-btn mz-btn--ghost mz-select__retry" onClick={retry}>{messages.retry}</button>
        </span>
      ) : null}
    </div>
  );
});
