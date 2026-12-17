"use client";

import { useCallback, useEffect, useId, useLayoutEffect, useMemo, useRef, useState } from "react";
import type { CSSProperties, KeyboardEvent } from "react";
import { Icon } from "./Icon";
import { filterOptions, groupOptions, selectKey } from "./search-select-model";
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

/**
 * A select whose list can be searched: for lists that grow (accounts, customers, warehouses, categories) where a native
 * <select> becomes a long scroll. The field shows the chosen option; typing filters the list (Arabic spellings folded, every
 * word must match, codes searched too); arrows, Home/End, PageUp/PageDown, Enter and Escape work as in the ARIA combobox
 * pattern, and Enter never submits the form while the list is open. The list floats over the page (position: fixed), so a
 * table cell or a dialog with overflow does not cut it. It holds no sentence of its own: `messages` = useUiMessages().select.
 */
export function SearchSelect({
  label, options, messages, value, defaultValue = "", onChange, name, required, placeholder, clearable, hint, error, disabled,
  labelHidden, limit = 80, compact, open: forcedOpen,
}: Props) {
  const id = useId();
  const listId = `${id}-list`;
  const noteId = `${id}-note`;
  const [own, setOwn] = useState(defaultValue);
  const selected = value ?? own;
  const chosen = options.find((o) => o.value === selected);

  const [openState, setOpen] = useState(false);
  const open = forcedOpen ?? openState;
  const [query, setQuery] = useState<string | null>(null); // null: the field shows the chosen label
  const matches = useMemo(() => filterOptions(options, query ?? ""), [options, query]);
  const groups = useMemo(() => groupOptions(matches.slice(0, limit)), [matches, limit]);
  const shown = useMemo(() => groups.flatMap((g) => g.items), [groups]);
  const hidden = matches.length - shown.length;
  const [active, setActive] = useState(-1);

  const fieldRef = useRef<HTMLDivElement>(null);
  const boxRef = useRef<HTMLInputElement>(null);
  const listRef = useRef<HTMLDivElement>(null);
  const [place, setPlace] = useState<CSSProperties>({});

  // the list sits under the field, or above it when there is more room there; it follows the field while the page scrolls
  const measure = useCallback(() => {
    const field = boxRef.current;
    if (!field) return;
    const r = field.getBoundingClientRect();
    const viewH = window.visualViewport?.height ?? window.innerHeight;
    const below = viewH - r.bottom - 8;
    const above = r.top - 8;
    const up = below < 220 && above > below;
    const room = Math.max(120, Math.min(320, up ? above : below));
    setPlace({
      position: "fixed", left: r.left, width: r.width, maxHeight: room,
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

  function openList(at?: number) {
    setOpen(true);
    const idx = at ?? shown.findIndex((o) => o.value === selected);
    setActive(idx);
  }
  function close() {
    setOpen(false);
    setQuery(null);
    setActive(-1);
  }
  function choose(o: SelectOption) {
    if (o.disabled) return;
    if (value === undefined) setOwn(o.value);
    if (o.value !== selected) onChange?.(o.value);
    close();
  }
  function clear() {
    if (value === undefined) setOwn("");
    if (selected !== "") onChange?.("");
    close();
    boxRef.current?.focus();
  }

  function onKeyDown(e: KeyboardEvent<HTMLInputElement>) {
    const { action, prevent } = selectKey(e.key, e.altKey, { open, active, options: shown });
    if (prevent) e.preventDefault();
    if (action.type === "open") openList(action.active);
    else if (action.type === "move") setActive(action.active);
    else if (action.type === "pick") { const o = shown[action.index]; if (o) choose(o); }
    else if (action.type === "close") close();
  }

  const status = !open ? "" : matches.length === 0 ? messages.empty : messages.count(matches.length);
  const note = error ?? hint;
  const showClear = clearable && !required && selected !== "" && !disabled;
  const showCode = Boolean(chosen?.hint) && query === null;
  const indexOf = new Map(shown.map((o, i) => [o.value, i]));

  return (
    <div ref={fieldRef} className={`mz-field mz-select${error ? " mz-field--error" : ""}${open ? " is-open" : ""}${showClear ? " mz-select--clear" : ""}${showCode ? " mz-select--code" : ""}${compact ? " mz-select--compact" : ""}`}>
      <label htmlFor={id} className={labelHidden ? "mz-sr" : "mz-field__label"}>{label}</label>
      <div className="mz-select__box">
        <input
          ref={boxRef} id={id} className="mz-field__input mz-select__input" type="text" role="combobox" autoComplete="off"
          spellCheck={false} aria-autocomplete="list" aria-expanded={open} aria-controls={listId} aria-haspopup="listbox"
          aria-activedescendant={open && active >= 0 ? `${id}-o${active}` : undefined}
          aria-required={required || undefined} aria-invalid={error ? true : undefined} aria-describedby={note ? noteId : undefined}
          disabled={disabled} placeholder={placeholder}
          value={query ?? chosen?.label ?? ""}
          onChange={(e) => { setQuery(e.target.value); setOpen(true); setActive(-1); }}
          onFocus={(e) => e.currentTarget.select()}
          onClick={() => { if (!open) openList(); }}
          onBlur={close}
          onKeyDown={onKeyDown}
        />
        {showCode ? <span className="mz-select__code" aria-hidden="true"><span className="mz-code">{chosen?.hint}</span></span> : null}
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
      <div ref={listRef} className="mz-select__pop" style={place} hidden={!open}>
        <ul className="mz-select__list" role="listbox" id={listId} aria-label={label}>
          {groups.map((g, gi) => {
            const items = g.items.map((o) => {
              const i = indexOf.get(o.value) ?? -1;
              const cls = ["mz-select__option", i === active ? "is-active" : "", o.value === selected ? "is-selected" : ""].filter(Boolean).join(" ");
              return (
                <li key={o.value} id={`${id}-o${i}`} role="option" className={cls} aria-selected={o.value === selected} aria-disabled={o.disabled || undefined}
                  onMouseDown={(e) => { e.preventDefault(); choose(o); }} onMouseMove={() => { if (i !== active && !o.disabled) setActive(i); }}>
                  <span className="mz-select__label">{o.label}</span>
                  {o.hint ? <span className="mz-code" dir="ltr">{o.hint}</span> : null}
                  {o.value === selected ? <Icon name="check" size="sm" /> : null}
                </li>
              );
            });
            if (g.group === undefined) return items;
            // the group's index, not its text: a label may hold spaces or anything else an id must not (review)
            const gid = `${id}-g${gi}`;
            return (
              <li key={`g:${g.group}`} role="presentation">
                <span id={gid} className="mz-select__group" aria-hidden="true">{g.group}</span>
                <ul role="group" aria-labelledby={gid}>{items}</ul>
              </li>
            );
          })}
        </ul>
        {matches.length === 0 ? <p className="mz-select__note mz-meta" aria-hidden="true">{messages.empty}</p> : null}
        {hidden > 0 ? <p className="mz-select__note mz-meta" aria-hidden="true">{messages.more(hidden)}</p> : null}
      </div>
      {note ? <span id={noteId} className="mz-field__hint" role={error ? "alert" : undefined}>{note}</span> : null}
    </div>
  );
}
