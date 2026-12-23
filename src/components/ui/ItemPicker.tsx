"use client";

import { useId, useState } from "react";
import type { KeyboardEvent, ReactNode, Ref } from "react";
import { comboAction } from "./combobox-model";
import { activeFor } from "./line-grid-model";

export type PickerOption = { id: string; primary: string; secondary?: string; meta?: string;
  /** a longer line under the name (an item's description), two lines at most */
  note?: string;
  /** the item's picture in its fixed box; an option without one draws no box */
  picture?: ReactNode };

/**
 * Search-as-you-type picker (name, code or barcode) built on the ARIA combobox pattern. It only shows what it is given: the parent
 * owns the query, the request (item_lookup through /api/inventory/lookup), the debounce and what happens on a pick, so no feature
 * logic lives here.
 *
 * Scanner-safe: Enter never submits the form. With an option highlighted it picks it; otherwise `onEnter(query)` is called so the
 * parent can resolve the exact typed code (a scanner types the code and presses Enter before any answer arrives).
 */
export function ItemPicker({ label, query, onQueryChange, options, onPick, onEnter, loading, loadingLabel, emptyLabel, countLabel, hint, error, disabled, open: forcedOpen, inputRef, emptyBelow = false }: {
  label: string;
  query: string;
  onQueryChange: (query: string) => void;
  options: PickerOption[];
  onPick: (option: PickerOption) => void;
  onEnter?: (query: string) => void;
  loading?: boolean;
  loadingLabel: string;
  emptyLabel: string;
  /** Announced politely when results arrive: useUiMessages().pickerCount (Arabic plurals). */
  countLabel: (count: number) => string;
  hint?: string;
  error?: string;
  disabled?: boolean;
  /** The search box, for a parent that gives it focus again (after a save, so the next scan lands in it). */
  inputRef?: Ref<HTMLInputElement>;
  /** Controls the list's visibility (tests and previews); normally left to the picker. */
  open?: boolean;
  /**
   * The page says «no match» itself, below the picker, with its action (the sale form's «أضف صنفاً»): the picker draws no line of its own
   * (it is still announced). Otherwise that line, gone on blur, moved the action up under a pressed mouse and the click was lost.
   */
  emptyBelow?: boolean;
}) {
  const id = useId();
  const listId = `${id}-list`;
  const [openState, setOpen] = useState(false);
  const [activeState, setActive] = useState<{ index: number; key: string }>({ index: -1, key: "" });
  // a highlight made on earlier results is dropped when the results change
  const optionsKey = options.map((o) => o.id).join("|");
  const active = activeFor(activeState.index, activeState.key, optionsKey);
  const setActiveIndex = (index: number) => setActive({ index, key: optionsKey });
  const open = forcedOpen ?? (openState && query.trim() !== "");
  const optionId = (i: number) => `${id}-opt-${i}`;
  const note = error ?? hint;

  function onKeyDown(e: KeyboardEvent<HTMLInputElement>) {
    const a = comboAction(e.key, { open, active, count: options.length, query });
    if (a.prevent) e.preventDefault();
    if (a.type === "open") { setOpen(true); setActiveIndex(a.index); }
    else if (a.type === "move") { setOpen(true); setActiveIndex(a.index); }
    else if (a.type === "pick") { const o = options[a.index]; if (o) { onPick(o); setOpen(false); setActiveIndex(-1); } }
    else if (a.type === "submit-query") onEnter?.(query.trim());
    else if (a.type === "close") { setOpen(false); setActiveIndex(-1); }
  }

  // one status node, always in the page: screen readers announce a live region when its text changes, not reliably when it is
  // inserted with its text (m3-7)
  const status = !open ? "" : loading ? loadingLabel : options.length > 0 ? countLabel(options.length) : emptyLabel;
  let list: ReactNode = null;
  if (open) {
    list = (
      <>
        {options.length > 0 ? (
          <ul className="mz-combo__list" role="listbox" id={listId} aria-label={label}>
            {options.map((o, i) => (
              <li key={o.id} id={optionId(i)} role="option" aria-selected={i === active} className={`mz-combo__option${i === active ? " is-active" : ""}${o.picture ? " mz-combo__option--pic" : ""}`}
                onMouseDown={(e) => { e.preventDefault(); onPick(o); setOpen(false); setActiveIndex(-1); }}>
                {o.picture}
                <OptionText option={o} />
              </li>
            ))}
          </ul>
        ) : null}
        {loading || (options.length === 0 && !emptyBelow) ? <p className="mz-combo__status mz-meta" aria-hidden="true">{loading ? loadingLabel : emptyLabel}</p> : null}
      </>
    );
  }

  return (
    <div className={`mz-field mz-combo${error ? " mz-field--error" : ""}`}>
      <label htmlFor={id} className="mz-field__label">{label}</label>
      <input
        ref={inputRef} id={id} className="mz-field__input" type="search" role="combobox" aria-autocomplete="list" aria-expanded={open} aria-controls={open && options.length > 0 ? listId : undefined}
        aria-activedescendant={open && active >= 0 ? optionId(active) : undefined} aria-invalid={error ? true : undefined} aria-describedby={note ? `${id}-note` : undefined}
        autoComplete="off" dir="auto" value={query} disabled={disabled}
        onChange={(e) => { onQueryChange(e.target.value); setOpen(true); setActiveIndex(-1); }}
        onFocus={() => setOpen(true)}
        onBlur={() => setOpen(false)}
        onKeyDown={onKeyDown}
      />
      <p className="mz-sr" role="status" aria-live="polite">{status}</p>
      {list}
      {note ? <span id={`${id}-note`} className="mz-field__hint" role={error ? "alert" : undefined}>{note}</span> : null}
    </div>
  );
}

function OptionText({ option: o }: { option: PickerOption }) {
  const text = (
    <>
      <span>{o.primary}</span>
      {o.secondary ? <span className="mz-code">{o.secondary}</span> : null}
      {o.meta ? <span className="mz-meta">{o.meta}</span> : null}
      {o.note ? <span className="mz-meta mz-combo__note">{o.note}</span> : null}
    </>
  );
  return o.picture ? <span className="mz-combo__text">{text}</span> : text;
}
