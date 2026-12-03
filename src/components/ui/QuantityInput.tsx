"use client";

import { useId } from "react";
import { normalizeQuantity, quantityProblem } from "@/lib/money/numerals";

/**
 * A quantity with its unit. The number is typed left-to-right with the decimal keypad; Arabic-Indic digits and separators typed on an
 * Arabic keyboard are turned into Latin digits as they are entered (`onChange` always gets Latin text). The unit is either a fixed
 * name (`unit`) or a choice (`units`, `unitValue`, `onUnitChange`, `unitLabel`). No arithmetic and no unit conversion happens here.
 *
 * Ruling R41: an ASCII comma is refused with a field error (the server refuses a decimal comma, and thousands vs decimal is never
 * guessed); U+066C is stripped, U+066B and "." are the decimal point. `decimals` is how many decimal places the unit allows
 * (0 for pieces, 3 for kg): more is refused with a field error. `messages` replaces the default Arabic texts.
 */
export const QUANTITY_MESSAGES = {
  comma: "اكتب الرقم بلا فاصلة وبنقطة عشرية، مثل 1500.5",
  decimals: (n: number) => (n === 0 ? "هذه الوحدة لا تقبل كسوراً: اكتب عدداً صحيحاً" : `الحد الأقصى ${n} خانات بعد النقطة العشرية`),
};

export function QuantityInput({ label, value, onChange, unit, units, unitValue, onUnitChange, unitLabel, hint, error: serverError, disabled, decimals, messages }: {
  label: string; value: string; onChange: (value: string) => void;
  unit?: string; units?: { value: string; label: string }[]; unitValue?: string; onUnitChange?: (unit: string) => void; unitLabel?: string;
  hint?: string; error?: string; disabled?: boolean; decimals?: number; messages?: { comma: string; decimals: (n: number) => string };
}) {
  const id = useId();
  const m = messages ?? QUANTITY_MESSAGES;
  const problem = quantityProblem(value, decimals);
  const error = serverError ?? (problem === "comma" ? m.comma : problem === "decimals" ? m.decimals(decimals ?? 0) : undefined);
  const note = error ?? hint;
  return (
    <div className={`mz-field mz-qty${error ? " mz-field--error" : ""}`}>
      <label htmlFor={id} className="mz-field__label">{label}</label>
      <div className="mz-qty__row">
        <input id={id} className="mz-field__input" inputMode="decimal" dir="ltr" autoComplete="off" value={value} disabled={disabled}
          aria-invalid={error ? true : undefined} aria-describedby={note ? `${id}-note` : undefined}
          onChange={(e) => onChange(normalizeQuantity(e.target.value))} />
        {units ? (
          <select className="mz-field__input mz-qty__unit" aria-label={unitLabel ?? label} value={unitValue} disabled={disabled} onChange={(e) => onUnitChange?.(e.target.value)}>
            {units.map((u) => <option key={u.value} value={u.value}>{u.label}</option>)}
          </select>
        ) : unit ? <span className="mz-qty__name">{unit}</span> : null}
      </div>
      {note ? <span id={`${id}-note`} className="mz-field__hint" role={error ? "alert" : undefined}>{note}</span> : null}
    </div>
  );
}
