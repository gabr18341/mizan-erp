"use client";

import { useId } from "react";
import { normalizeQuantity, quantityProblem } from "@/lib/money/numerals";
import type { QuantityProblem } from "@/lib/money/numerals";
import type { QuantityMessages } from "@/lib/hooks/useUiMessages";

/** The field error for a quantity problem (R41a), from useUiMessages().quantity. */
export function quantityMessage(problem: QuantityProblem, m: QuantityMessages, decimals?: number): string | undefined {
  if (problem === "comma") return m.comma;
  if (problem === "grouping") return m.grouping;
  if (problem === "format") return m.format;
  if (problem === "decimals") return m.decimals(decimals ?? 0);
  return undefined;
}

/**
 * A quantity with its unit. The number is typed left-to-right with the decimal keypad; Arabic-Indic and Persian digits are turned into
 * Latin digits as they are entered and U+066B into "." (`onChange` gets that text; read the value with parseQuantity). The unit is
 * either a fixed name (`unit`) or a choice (`units`, `unitValue`, `onUnitChange`, `unitLabel`). No arithmetic, no unit conversion.
 *
 * Ruling R41a: an ASCII comma is refused; U+066C only in strict 3-digit groups (١٬٥٠٠); "1.5.2", "1e3", a sign and other stray
 * characters are refused, never reshaped; `decimals` is how many decimal places the unit allows (0 for pieces, 3 for kg). Each problem
 * shows its field error from `messages` (useUiMessages().quantity).
 */
export function QuantityInput({ label, value, onChange, unit, units, unitValue, onUnitChange, unitLabel, hint, error: serverError, disabled, decimals, messages, labelHidden, onCommit }: {
  label: string; value: string; onChange: (value: string) => void;
  unit?: string; units?: { value: string; label: string }[]; unitValue?: string; onUnitChange?: (unit: string) => void; unitLabel?: string;
  hint?: string; error?: string; disabled?: boolean; decimals?: number; messages: QuantityMessages;
  /** Screen-reader-only label (inside a table cell, whose column header shows it). */ labelHidden?: boolean;
  /** The number is finished: the field was left, or Enter was pressed in it. */ onCommit?: () => void;
}) {
  const id = useId();
  const error = serverError ?? quantityMessage(quantityProblem(value, decimals), messages, decimals);
  const note = error ?? hint;
  return (
    <div className={`mz-field mz-qty${error ? " mz-field--error" : ""}`}>
      <label htmlFor={id} className={labelHidden ? "mz-sr" : "mz-field__label"}>{label}</label>
      <div className={units ? "mz-qty__row mz-qty__row--units" : "mz-qty__row"}>
        <input id={id} className="mz-field__input" inputMode="decimal" dir="ltr" autoComplete="off" value={value} disabled={disabled}
          aria-invalid={error ? true : undefined} aria-describedby={note ? `${id}-note` : undefined}
          onChange={(e) => onChange(normalizeQuantity(e.target.value))} onBlur={onCommit}
          onKeyDown={onCommit ? (e) => { if (e.key === "Enter" && !e.nativeEvent.isComposing) { e.preventDefault(); onCommit(); } } : undefined} />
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
