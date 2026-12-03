"use client";

import { useEffect, useState } from "react";
import { displayToIso, isoToDisplay, todayIso } from "@/lib/date/dates";
import { Field } from "./Field";
import { Columns } from "./layout";

export const DATE_MESSAGES = { placeholder: "يوم/شهر/سنة", invalid: "اكتب التاريخ هكذا: يوم/شهر/سنة، مثل 31/12/2026" };

/**
 * A calendar date. The value is always ISO text (yyyy-mm-dd); the screen always shows day/month/year, whatever the browser's locale
 * (a native date input would show 12/31/2026 in an English browser). Typed left-to-right, Arabic digits allowed, "/", "-" or "."
 * between the parts. `defaultToday` (an IANA zone, the company's) fills an empty field with the company's calendar day on mount:
 * never the UTC day, which is wrong for two hours every night at UTC+2.
 */
export function DateInput({ label, value, onChange, hint, error, disabled, required, defaultToday, invalidMessage = DATE_MESSAGES.invalid }: {
  label: string; value: string; onChange: (value: string) => void; hint?: string; error?: string; disabled?: boolean; required?: boolean;
  defaultToday?: string; invalidMessage?: string;
}) {
  const [typed, setTyped] = useState<string | null>(null); // what the person is typing while it is not (yet) a real date
  useEffect(() => {
    if (defaultToday && value === "") onChange(todayIso(defaultToday));
    // only on mount: a person who clears the field means it
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  const shown = typed ?? isoToDisplay(value);
  const bad = typed !== null && typed.trim() !== "";
  return (
    <Field
      label={label} type="text" inputMode="numeric" dir="ltr" autoComplete="off" placeholder={DATE_MESSAGES.placeholder}
      value={shown} hint={hint} error={error ?? (bad ? invalidMessage : undefined)} disabled={disabled} required={required}
      onChange={(e) => {
        const text = e.target.value;
        if (text.trim() === "") { setTyped(null); onChange(""); return; }
        const iso = displayToIso(text);
        if (iso) { setTyped(null); onChange(iso); } else setTyped(text);
      }}
    />
  );
}

/** True when both dates are given and `from` is after `to` (ISO dates compare as text). */
export const isRangeInvalid = (from: string, to: string): boolean => from !== "" && to !== "" && from > to;

/** From and to dates side by side (stacked on a phone) with the "start after end" message under the end date. */
export function DateRange({ from, to, onChange, fromLabel, toLabel, invalidMessage, disabled, hint, required, fromError, toError }: {
  from: string; to: string; onChange: (range: { from: string; to: string }) => void; fromLabel: string; toLabel: string; invalidMessage: string; disabled?: boolean;
  /** Shown under both dates. */
  hint?: string; required?: boolean;
  /** Server errors per field; the end date's own error wins over the "start after end" message. */
  fromError?: string; toError?: string;
}) {
  return (
    <div>
    <Columns>
      <DateInput label={fromLabel} value={from} onChange={(v) => onChange({ from: v, to })} disabled={disabled} required={required} error={fromError} />
      <DateInput label={toLabel} value={to} onChange={(v) => onChange({ from, to: v })} disabled={disabled} required={required} error={toError ?? (isRangeInvalid(from, to) ? invalidMessage : undefined)} />
    </Columns>
    {hint ? <span className="mz-field__hint">{hint}</span> : null}
    </div>
  );
}
