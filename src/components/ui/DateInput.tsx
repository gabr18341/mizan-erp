import { Field } from "./Field";
import { Columns } from "./layout";

/** A calendar date as ISO text (yyyy-mm-dd), typed or picked, left-to-right. */
export function DateInput({ label, value, onChange, min, max, hint, error, disabled, required }: {
  label: string; value: string; onChange: (value: string) => void; min?: string; max?: string; hint?: string; error?: string; disabled?: boolean; required?: boolean;
}) {
  return <Field label={label} type="date" dir="ltr" value={value} min={min} max={max} hint={hint} error={error} disabled={disabled} required={required} onChange={(e) => onChange(e.target.value)} />;
}

/** True when both dates are given and `from` is after `to` (ISO dates compare as text). */
export const isRangeInvalid = (from: string, to: string): boolean => from !== "" && to !== "" && from > to;

/** From and to dates side by side (stacked on a phone) with the "start after end" message under the end date. */
export function DateRange({ from, to, onChange, fromLabel, toLabel, invalidMessage, disabled }: {
  from: string; to: string; onChange: (range: { from: string; to: string }) => void; fromLabel: string; toLabel: string; invalidMessage: string; disabled?: boolean;
}) {
  return (
    <Columns>
      <DateInput label={fromLabel} value={from} max={to || undefined} onChange={(v) => onChange({ from: v, to })} disabled={disabled} />
      <DateInput label={toLabel} value={to} min={from || undefined} onChange={(v) => onChange({ from, to: v })} disabled={disabled} error={isRangeInvalid(from, to) ? invalidMessage : undefined} />
    </Columns>
  );
}
