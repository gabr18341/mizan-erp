import { useId } from "react";
import type { InputHTMLAttributes, ReactNode, Ref, SelectHTMLAttributes, TextareaHTMLAttributes } from "react";

type Base = { label: string; hint?: string; error?: string; /** The label is read by screen readers only (a field inside a table cell, whose column header shows it). */ labelHidden?: boolean };
type InputProps = Base & { as?: "input"; ref?: Ref<HTMLInputElement>; /** values already used, offered while typing (any other may be typed) */ suggestions?: readonly string[] } & Omit<InputHTMLAttributes<HTMLInputElement>, "id">;
type SelectProps = Base & { as: "select"; children: ReactNode } & Omit<SelectHTMLAttributes<HTMLSelectElement>, "id">;
type TextareaProps = Base & { as: "textarea" } & Omit<TextareaHTMLAttributes<HTMLTextAreaElement>, "id">;

function Input({ common, suggestions, ...rest }: { common: { id: string } & InputHTMLAttributes<HTMLInputElement>; suggestions?: readonly string[]; ref?: Ref<HTMLInputElement> } & InputHTMLAttributes<HTMLInputElement>) {
  if (!suggestions?.length) return <input {...common} {...rest} />;
  return (
    <>
      <input {...common} {...rest} list={`${common.id}-list`} />
      <datalist id={`${common.id}-list`}>{suggestions.map((s) => <option key={s} value={s} />)}</datalist>
    </>
  );
}

/** Label above the control, hint or error below. Numeric fields pass inputMode="decimal" dir="ltr". */
export function Field(props: InputProps | SelectProps | TextareaProps) {
  const id = useId();
  const noteId = `${id}-note`;
  const { label, hint, error, labelHidden, as: kind = "input", ...rest } = props;
  const note = error ?? hint;
  const common = {
    id,
    className: "mz-field__input",
    "aria-invalid": error ? true : undefined,
    "aria-describedby": note ? noteId : undefined,
  };
  return (
    <div className={`mz-field${error ? " mz-field--error" : ""}`}>
      <label htmlFor={id} className={labelHidden ? "mz-sr" : "mz-field__label"}>
        {label}
      </label>
      {kind === "select" ? (
        <select {...common} {...(rest as SelectHTMLAttributes<HTMLSelectElement>)} />
      ) : kind === "textarea" ? (
        <textarea {...common} {...(rest as TextareaHTMLAttributes<HTMLTextAreaElement>)} />
      ) : (
        <Input common={common} {...(rest as InputHTMLAttributes<HTMLInputElement> & { suggestions?: readonly string[] })} />
      )}
      {note ? (
        <span id={noteId} className="mz-field__hint" role={error ? "alert" : undefined}>
          {note}
        </span>
      ) : null}
    </div>
  );
}
