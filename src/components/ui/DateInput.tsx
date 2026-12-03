"use client";

import { useEffect, useId, useRef, useState } from "react";
import { dateProblem, displayToIso, isoToDisplay, maskDateInput, todayIso } from "@/lib/date/dates";
import type { DateProblem } from "@/lib/date/dates";
import type { DateMessages } from "@/lib/hooks/useUiMessages";
import { Icon } from "./Icon";
import { Columns } from "./layout";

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
 * The calendar button opens the platform's own date picker (iOS Safari, Android Chrome, desktop) on a hidden native date input and
 * writes the chosen day back. `name` adds a hidden input carrying the ISO value for a native form submit. `defaultToday` (an IANA zone,
 * the company's) fills an empty field with the company's calendar day on mount, never the UTC day. Texts come from `messages`
 * (useUiMessages().date).
 */
export function DateInput({ label, value, onChange, messages, hint, error, disabled, required, defaultToday, min, max, name, refuse }: {
  label: string; value: string; onChange: (value: string) => void; messages: DateMessages;
  hint?: string; error?: string; disabled?: boolean; required?: boolean; defaultToday?: string;
  /** ISO limits, also given to the native picker. */
  min?: string; max?: string;
  name?: string;
  /** A rule of the caller that refuses the current value (DateRange: the end before the start); shown at once. */
  refuse?: string;
}) {
  const id = useId();
  const noteId = `${id}-note`;
  const input = useRef<HTMLInputElement>(null);
  const native = useRef<HTMLInputElement>(null);
  const [typed, setTyped] = useState<string | null>(null); // what is in the field while it is not (yet) the value's own display
  const [checked, setChecked] = useState(false); // the person left the field or submitted the form: problems are shown from now on
  useEffect(() => {
    if (defaultToday && value === "") onChange(todayIso(defaultToday));
    // only on mount: a person who clears the field means it
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  // a submit of the surrounding form shows the problems too (the app's forms are noValidate: the server validates)
  useEffect(() => {
    const form = input.current?.form;
    if (!form) return;
    const onSubmit = () => setChecked(true);
    form.addEventListener("submit", onSubmit, true);
    return () => form.removeEventListener("submit", onSubmit, true);
  }, []);

  const shown = typed ?? isoToDisplay(value);
  const local = checked ? problemText(dateProblem(shown, { required, min, max }), messages, min, max) : undefined;
  const fieldError = error ?? refuse ?? local;
  const note = fieldError ?? hint;

  function take(text: string) {
    const iso = displayToIso(text);
    const ok = iso !== null && dateProblem(text, { min, max }) === null;
    setTyped(ok && isoToDisplay(iso) === text ? null : text);
    onChange(ok ? iso : "");
  }

  function openPicker() {
    const el = native.current;
    if (!el) return;
    try {
      if (typeof el.showPicker === "function") { el.showPicker(); return; }
    } catch { /* not allowed here (an old browser, a cross-origin frame): fall back to focusing the native input */ }
    el.focus();
    el.click();
  }

  return (
    <div className={`mz-field mz-date${fieldError ? " mz-field--error" : ""}`}>
      <label htmlFor={id} className="mz-field__label">{label}</label>
      <div className="mz-date__row">
        <input
          ref={input} id={id} type="text" className="mz-field__input" inputMode="numeric" dir="ltr" autoComplete="off" enterKeyHint="next"
          placeholder={messages.placeholder} value={shown} disabled={disabled} required={required}
          aria-invalid={fieldError ? true : undefined} aria-describedby={note ? noteId : undefined}
          onChange={(e) => {
            const el = e.target;
            // reshape only when the caret is at the end: an edit in the middle is kept as typed and checked on blur
            const atEnd = el.selectionStart === null || el.selectionStart === el.value.length;
            take(atEnd ? maskDateInput(el.value) : el.value);
          }}
          onBlur={() => {
            setChecked(true);
            if (typed !== null) take(maskDateInput(typed));
          }}
        />
        <button type="button" className="mz-btn mz-date__pick" onClick={openPicker} disabled={disabled} aria-label={`${messages.pick} — ${label}`}>
          <Icon name="calendar" />
        </button>
        <input
          ref={native} type="date" className="mz-date__native" tabIndex={-1} aria-hidden="true" value={value} min={min} max={max} disabled={disabled}
          onClick={() => { try { native.current?.showPicker?.(); } catch { /* the platform opened its picker itself (iOS, Android) */ } }}
          onChange={(e) => { setTyped(null); setChecked(true); onChange(e.target.value); }}
        />
      </div>
      {name ? <input type="hidden" name={name} value={value} /> : null}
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
