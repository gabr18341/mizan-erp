"use client";

import { useEffect, useId, useRef, useState } from "react";
import { dateProblem, displayToIso, isoToDisplay, maskDateInput, nativeDatePick, todayIso } from "@/lib/date/dates";
import type { DateProblem } from "@/lib/date/dates";
import type { DateMessages } from "@/lib/hooks/useUiMessages";
import { Icon } from "./Icon";
import { Columns } from "./layout";
import { onSay, stopSubmit, UNREAD_DATE } from "./unread-date";

export type { DateMessages } from "@/lib/hooks/useUiMessages";

const problemText = (p: DateProblem, m: DateMessages, min?: string, max?: string): string | undefined =>
  p === "required" ? m.required : p === "format" ? m.format : p === "notReal" ? m.notReal
    : p === "min" ? m.before(isoToDisplay(min ?? "")) : p === "max" ? m.after(isoToDisplay(max ?? "")) : undefined;

/**
 * A calendar date. The value is always ISO text (yyyy-mm-dd, "" while there is no valid date); the field always shows day/month/year,
 * whatever the browser's locale (a native date input would show 12/31/2026 in an English browser).
 *
 * Typing (C3-2): digits only work, because an iPhone's numeric keypad has no "/": 25122026 shows 25/12/2026, the "/" appearing as the
 * next part starts. "/", "-", "." and spaces are accepted, as are Arabic-Indic and Persian digits and a pasted ISO date. Problems are
 * shown when the person leaves the field or the form is submitted, never on the first keystroke: an unfinished entry, a day that does
 * not exist (31/02) and a date outside `min`..`max` (ISO) get the Arabic field error, linked by aria-describedby.
 *
 * Text that is not a date the field takes is never sent as an empty field (T009 review): the submit of the form stops here, at the field, with its
 * error; a button that saves without a submit asks stopAtUnreadDate (./unread-date). A `textName` field sends its text, which the server reads.
 *
 * The calendar button opens the platform's own date picker (iOS Safari, Android Chrome, desktop) on a hidden native date input and
 * writes the chosen day back. `name` adds a hidden input carrying the ISO value for a native form submit. `textName` instead gives the
 * visible field itself that name (it submits the day/month/year as typed): a GET filter form then works before JavaScript loads, and
 * the server reads the text (a report's filterDate). The two are exclusive. `defaultToday` (an IANA zone,
 * the company's) fills an empty field with the company's calendar day on mount, never the UTC day. Texts come from `messages`
 * (useUiMessages().date).
 */
export function DateInput({ label, value, onChange, messages, hint, error, disabled, required, defaultToday, min, max, name, textName, initialText, refuse, labelHidden }: {
  label: string; value: string; onChange: (value: string) => void; messages: DateMessages;
  hint?: string; error?: string; disabled?: boolean; required?: boolean; defaultToday?: string;
  /** ISO limits, also given to the native picker. */
  min?: string; max?: string;
  name?: string;
  /** The visible field is submitted under this name as typed (GET filter forms that work before JavaScript); no hidden input. */
  textName?: string;
  /** Text shown at first instead of the value's display (a filter value the server refused, kept as typed). */
  initialText?: string;
  /** A rule of the caller that refuses the current value (DateRange: the end before the start); shown at once. */
  refuse?: string;
  /** Screen-reader-only label (a field in a table cell). */
  labelHidden?: boolean;
}) {
  const id = useId();
  const noteId = `${id}-note`;
  const input = useRef<HTMLInputElement>(null);
  const native = useRef<HTMLInputElement>(null);
  const button = useRef<HTMLButtonElement>(null);
  // the native control is being typed into (no showPicker: it was made reachable for the moment), so focus must stay on it (m5-1)
  const typingNative = useRef(false);
  // what is in the field while it is not (yet) the value's own display, and the value it was sent as: a different value from the
  // parent (a reset filter, a loaded draft) replaces it (m4-1)
  const [typed, setTyped] = useState<{ text: string; for: string } | null>(initialText ? { text: initialText, for: value } : null);
  // the problem shown: set when the person leaves the field or submits, cleared at once when fixed, never set while typing (m4-2)
  const [shownError, setShownError] = useState<string | undefined>(undefined);
  const [seen, setSeen] = useState(value);
  if (value !== seen) {
    setSeen(value);
    if (!typed || typed.for !== value) { setTyped(null); setShownError(undefined); }
  }
  // m5-3: the typed text wins while it is there; a value from the parent that is not what was typed already dropped it above (the `seen`
  // block), so a parent that applies onChange later (a transition, a URL-driven filter) does not bring the old date back meanwhile
  const shown = typed ? typed.text : isoToDisplay(value);
  const problemOf = (text: string) => problemText(dateProblem(text, { required, min, max }), messages, min, max);
  // something is written that the parent was not handed: it holds "", or (a page that keeps its last good day) another day than the one on the screen
  const unread = !disabled && !textName && typed !== null && shown.trim() !== "" && dateProblem(shown, { min, max }) !== null;
  const current = useRef({ shown, problemOf, unread });
  useEffect(() => { current.current = { shown, problemOf, unread }; });

  // the native control is not controlled by React (m5-1): React would put the old value back after every keystroke typed into it on a
  // browser without showPicker; it follows the value whenever it is not the one being typed into
  useEffect(() => {
    const el = native.current;
    if (el && document.activeElement !== el && el.value !== value) el.value = value;
  }, [value]);

  const defaulted = useRef(false);
  useEffect(() => {
    // once per mount, not again when Next shows a hidden page again: a person who cleared the field means it
    if (defaulted.current) return;
    defaulted.current = true;
    if (defaultToday && value === "") onChange(todayIso(defaultToday));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  // a submit of the surrounding form shows the problem too (the app's forms are noValidate: the server validates); a reset forgets
  // what was typed and the shown problem
  useEffect(() => {
    const el = input.current;
    if (!el) return;
    const say = () => setShownError(current.current.problemOf(current.current.shown));
    const deaf = onSay(el, say);
    const form = el.form;
    if (!form) return deaf;
    const onSubmit = (e: Event) => { say(); if (current.current.unread) stopSubmit(e, el); };
    const onReset = () => { setTyped(null); setShownError(undefined); };
    form.addEventListener("submit", onSubmit, true);
    form.addEventListener("reset", onReset);
    return () => { deaf(); form.removeEventListener("submit", onSubmit, true); form.removeEventListener("reset", onReset); };
  }, []);

  const fieldError = error ?? refuse ?? shownError;
  const note = fieldError ?? hint;

  function take(text: string) {
    const iso = displayToIso(text);
    const ok = iso !== null && dateProblem(text, { min, max }) === null;
    const next = ok ? iso : "";
    setTyped(ok && isoToDisplay(iso) === text ? null : { text, for: next });
    if (problemOf(text) === undefined) setShownError(undefined);
    onChange(next);
  }

  function openPicker() {
    const el = native.current;
    if (!el) return;
    try {
      if (typeof el.showPicker === "function") { el.showPicker(); return; }
    } catch { /* not allowed here (a cross-origin frame): fall back to the native input itself */ }
    // no showPicker (Safari < 16): the native input is made reachable for the moment (focusable, not hidden from screen readers), so
    // the platform's own date control can be used; it goes back to hidden when it loses focus (m4-5)
    el.removeAttribute("aria-hidden");
    el.tabIndex = 0;
    typingNative.current = true;
    el.focus();
    el.click();
  }

  return (
    <div className={`mz-field mz-date${fieldError ? " mz-field--error" : ""}`}>
      <label htmlFor={id} className={labelHidden ? "mz-sr" : "mz-field__label"}>{label}</label>
      <div className="mz-date__row">
        <input
          ref={input} id={id} type="text" name={textName} className="mz-field__input" inputMode="numeric" dir="ltr" autoComplete="off" enterKeyHint="next"
          {...(unread ? { [UNREAD_DATE]: "" } : {})} placeholder={messages.placeholder} value={shown} disabled={disabled} required={required}
          aria-invalid={fieldError ? true : undefined} aria-describedby={note ? noteId : undefined}
          onChange={(e) => {
            const el = e.target;
            // an input method is still composing (m4-4): keep its text as it is, reshape when the composition ends
            if ((e.nativeEvent as InputEvent).isComposing) { setTyped({ text: el.value, for: value }); return; }
            // reshape only when the caret is at the end: an edit in the middle is kept as typed and checked on blur
            const atEnd = el.selectionStart === null || el.selectionStart === el.value.length;
            take(atEnd ? maskDateInput(el.value) : el.value);
          }}
          onCompositionEnd={(e) => take(maskDateInput(e.currentTarget.value))}
          onBlur={() => setShownError(problemOf(shown))}
        />
        <button ref={button} type="button" className="mz-btn mz-date__pick" onClick={openPicker} disabled={disabled} aria-label={`${messages.pick} — ${label}`}>
          <Icon name="calendar" />
        </button>
        <input
          ref={native} type="date" className="mz-date__native" tabIndex={-1} aria-hidden="true" defaultValue={value} min={min} max={max} disabled={disabled}
          onClick={() => { try { native.current?.showPicker?.(); } catch { /* the platform opened its picker itself (iOS, Android) */ } }}
          onChange={(e) => {
            // a picked day is checked like a typed one (min/max, a year still being typed); focus goes back to the calendar button (the
            // opener: no keyboard pops up on a phone) only when the native control had it and is not being typed into (m5-1)
            const pick = nativeDatePick(e.target.value, { required, min, max });
            // a date still being typed into the native control (no showPicker): Chrome reports "" or a year 0002 between keystrokes; leave
            // everything as it is, since giving the parent "" would re-render the control and reset the segments typed so far
            if (pick.unfinished || (e.target.value === "" && typingNative.current)) return;
            setTyped(pick.value !== "" && pick.problem === null ? null : { text: pick.text, for: pick.value });
            setShownError(problemText(pick.problem, messages, min, max));
            onChange(pick.value);
            if (document.activeElement === e.currentTarget && !typingNative.current) button.current?.focus();
          }}
          onBlur={(e) => { e.currentTarget.setAttribute("aria-hidden", "true"); e.currentTarget.tabIndex = -1; typingNative.current = false; }}
        />
      </div>
      {name && !textName ? <input type="hidden" name={name} value={value} /> : null}
      {note ? <span id={noteId} className="mz-field__hint" role={fieldError ? "alert" : undefined}>{note}</span> : null}
    </div>
  );
}

/** True when both dates are given and `from` is after `to` (ISO dates compare as text). */
export const isRangeInvalid = (from: string, to: string): boolean => from !== "" && to !== "" && from > to;

/** From and to dates side by side (stacked on a phone) with the "start after end" message under the end date. */
export function DateRange({ from, to, onChange, fromLabel, toLabel, invalidMessage, messages, disabled, hint, required, fromError, toError, min, max }: {
  from: string; to: string; onChange: (range: { from: string; to: string }) => void; fromLabel: string; toLabel: string; invalidMessage: string;
  messages: DateMessages; disabled?: boolean;
  /** Shown under both dates. */
  hint?: string; required?: boolean;
  /** Server errors per field; the end date's own error wins over the "start after end" message. */
  fromError?: string; toError?: string;
  /** ISO limits for both dates. */
  min?: string; max?: string;
}) {
  return (
    <div>
    <Columns>
      <DateInput label={fromLabel} value={from} onChange={(v) => onChange({ from: v, to })} messages={messages} disabled={disabled} required={required} error={fromError} min={min} max={max} />
      <DateInput label={toLabel} value={to} onChange={(v) => onChange({ from, to: v })} messages={messages} disabled={disabled} required={required} error={toError}
        refuse={isRangeInvalid(from, to) ? invalidMessage : undefined} min={min} max={max} />
    </Columns>
    {hint ? <span className="mz-field__hint">{hint}</span> : null}
    </div>
  );
}
