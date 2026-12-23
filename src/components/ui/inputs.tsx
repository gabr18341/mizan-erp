import { useId } from "react";
import type { InputHTMLAttributes, ReactNode, Ref, SelectHTMLAttributes, TextareaHTMLAttributes } from "react";
import { Field } from "./Field";

type Base = { label: string; hint?: string; error?: string; /** Screen-reader-only label (a field in a table cell). */ labelHidden?: boolean };

/** Single-line text with its label, hint and error. `ref` reaches the input (the POS scan box keeps focus through it). */
export function TextInput(props: Base & Omit<InputHTMLAttributes<HTMLInputElement>, "id"> & { ref?: Ref<HTMLInputElement>; suggestions?: readonly string[] }) {
  return <Field {...props} />;
}

/** A number, code or Latin text typed left-to-right with the numeric keypad. `integer` uses the integer keypad. */
export function NumberInput({ integer, ...props }: Base & { integer?: boolean } & Omit<InputHTMLAttributes<HTMLInputElement>, "id" | "inputMode" | "dir">) {
  return <Field {...props} inputMode={integer ? "numeric" : "decimal"} dir="ltr" />;
}

/** A Latin-script value (code, barcode, English name) typed left-to-right. */
export function CodeInput(props: Base & Omit<InputHTMLAttributes<HTMLInputElement>, "id" | "dir">) {
  return <Field {...props} dir="ltr" />;
}

/** Choose one from `options`, or pass <option> children for grouped or computed lists. */
export function Select({ options, children, ...props }: Base & { options?: { value: string; label: string }[]; children?: ReactNode } & Omit<SelectHTMLAttributes<HTMLSelectElement>, "id">) {
  return (
    <Field as="select" {...props}>
      {options ? options.map((o) => <option key={o.value} value={o.value}>{o.label}</option>) : children}
    </Field>
  );
}

export function Textarea(props: Base & Omit<TextareaHTMLAttributes<HTMLTextAreaElement>, "id">) {
  return <Field as="textarea" {...props} />;
}

/** A switch the user turns on or off; the sentence is its label. `error` shows under it. */
export function Checkbox({ label, error, ...rest }: { label: ReactNode; error?: string } & Omit<InputHTMLAttributes<HTMLInputElement>, "type" | "children">) {
  return (
    <>
      <label className="mz-check">
        <input type="checkbox" {...rest} />
        <span>{label}</span>
      </label>
      {error ? <span className="mz-field__hint" role="alert">{error}</span> : null}
    </>
  );
}

/** Two to four short choices side by side (one stock/service choice). `errors` are shown under the group. */
export function RadioGroup({ legend, name, value, options, onChange, errors, disabled }: {
  legend: string; name: string; value: string; options: { value: string; label: string }[]; onChange: (value: string) => void; errors?: (string | undefined)[]; disabled?: boolean;
}) {
  return (
    <fieldset className="mz-field mz-fieldset" disabled={disabled}>
      <legend className="mz-field__label">{legend}</legend>
      <div className="mz-seg">
        {options.map((o) => (
          <label key={o.value}>
            <input type="radio" name={name} checked={value === o.value} onChange={() => onChange(o.value)} />
            {o.label}
          </label>
        ))}
      </div>
      {errors?.filter(Boolean).map((e, i) => <span key={i} className="mz-field__hint" role="alert">{e}</span>)}
    </fieldset>
  );
}

/** Related controls that can be switched off together (a read-only section). */
export function Fieldset({ disabled, gap = "md", children }: { disabled?: boolean; gap?: "md" | "lg"; children: ReactNode }) {
  return <fieldset className={`mz-fieldset mz-stack${gap === "lg" ? " mz-stack--lg" : ""}`} disabled={disabled}>{children}</fieldset>;
}

/** A bare input inside a table cell (a price). The label is required because the column header is not read with it. */
export function CellInput({ label, invalid, ...rest }: { label: string; invalid?: boolean } & Omit<InputHTMLAttributes<HTMLInputElement>, "aria-label" | "aria-invalid">) {
  return <input className="mz-field__input mz-price-input" aria-label={label} aria-invalid={invalid ? true : undefined} dir="ltr" inputMode="decimal" {...rest} />;
}

/** A field the person cannot see (an id sent with a server action). */
export function HiddenInput({ name, value }: { name: string; value: string }) {
  return <input type="hidden" name={name} value={value} />;
}

/**
 * An on/off setting that takes effect as a whole (negative stock allowed). Announced as a switch. The visible track is the input's
 * own hit area (the input lies over it), so a pointer on the track, on the label text or Space on the focused switch all toggle it.
 * pending: the asked state is shown at once and announced busy (aria-busy) until the caller settles it; a change while pending is
 * ignored, and the control stays focusable (not disabled) so the keyboard does not lose its place.
 */
export function Switch({ label, hint, checked, onChange, disabled, pending }: { label: ReactNode; hint?: string; checked: boolean; onChange: (checked: boolean) => void; disabled?: boolean; pending?: boolean }) {
  const hintId = useId();
  return (
    <div className="mz-field">
      <label className="mz-switch">
        <input type="checkbox" role="switch" checked={checked} disabled={disabled} aria-busy={pending ? true : undefined} aria-describedby={hint ? hintId : undefined}
          onChange={(e) => { if (!pending) onChange(e.target.checked); }} />
        <span className="mz-switch__track" aria-hidden="true" />
        <span>{label}</span>
      </label>
      {hint ? <span id={hintId} className="mz-field__hint">{hint}</span> : null}
    </div>
  );
}

/**
 * A checkbox inside a table cell (a permissions matrix). The accessible name is required because the cell has no visible label.
 * pending: as Switch — the asked state shows at once, aria-busy until settled, changes ignored meanwhile, still focusable.
 */
export function CellCheckbox({ label, checked, onChange, disabled, pending }: { label: string; checked: boolean; onChange: (checked: boolean) => void; disabled?: boolean; pending?: boolean }) {
  return <input type="checkbox" className="mz-cell-check" aria-label={label} checked={checked} disabled={disabled} aria-busy={pending ? true : undefined}
    onChange={(e) => { if (!pending) onChange(e.target.checked); }} />;
}
