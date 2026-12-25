"use client";

import { useId, useState } from "react";
import type { InputHTMLAttributes } from "react";
import { Icon } from "./Icon";

/**
 * A password field with a button that shows what was typed (WCAG 3.3.8: paste and password managers keep working, and a
 * person can check a long password before sending it). Same label / hint / error layout as Field. The button is a toggle
 * (aria-pressed) with one fixed name, so it never contains the field's label text.
 */
export function PasswordField({
  label,
  hint,
  error,
  showLabel,
  visible = false,
  ...rest
}: { label: string; hint?: string; error?: string; /** The toggle's accessible name, e.g. «أظهر الحروف». */ showLabel: string;
  /** a password being chosen: it stands readable, so that a slip of the finger does not become a password nobody knows (T010); the button hides it */ visible?: boolean } & Omit<
  InputHTMLAttributes<HTMLInputElement>,
  "id" | "type"
>) {
  const id = useId();
  const noteId = `${id}-note`;
  const note = error ?? hint;
  // a caller's own aria-describedby stays: the note is added to it (E5-M8)
  const described = [rest["aria-describedby"], note ? noteId : undefined].filter(Boolean).join(" ") || undefined;
  const [shown, setShown] = useState(visible);
  return (
    <div className={`mz-field${error ? " mz-field--error" : ""}`}>
      <label htmlFor={id} className="mz-field__label">
        {label}
      </label>
      <div className="mz-password">
        <input
          {...rest}
          id={id}
          type={shown ? "text" : "password"}
          className="mz-field__input mz-password__input"
          aria-invalid={error ? true : undefined}
          aria-describedby={described}
        />
        <button
          type="button"
          className="mz-password__toggle"
          aria-label={showLabel}
          aria-pressed={shown}
          aria-controls={id}
          onClick={() => setShown((v) => !v)}
        >
          <Icon name={shown ? "eyeOff" : "eye"} />
        </button>
      </div>
      {note ? (
        <span id={noteId} className="mz-field__hint" role={error ? "alert" : undefined}>
          {note}
        </span>
      ) : null}
    </div>
  );
}
