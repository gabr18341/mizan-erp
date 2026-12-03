"use client";

import { useId } from "react";
import { normalizeQuantity } from "@/lib/money/numerals";

/**
 * A quantity with its unit. The number is typed left-to-right with the decimal keypad; Arabic-Indic digits and separators typed on an
 * Arabic keyboard are turned into Latin digits as they are entered (`onChange` always gets Latin text). The unit is either a fixed
 * name (`unit`) or a choice (`units`, `unitValue`, `onUnitChange`, `unitLabel`). No arithmetic and no unit conversion happens here.
 */
export function QuantityInput({ label, value, onChange, unit, units, unitValue, onUnitChange, unitLabel, hint, error, disabled }: {
  label: string; value: string; onChange: (value: string) => void;
  unit?: string; units?: { value: string; label: string }[]; unitValue?: string; onUnitChange?: (unit: string) => void; unitLabel?: string;
  hint?: string; error?: string; disabled?: boolean;
}) {
  const id = useId();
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
