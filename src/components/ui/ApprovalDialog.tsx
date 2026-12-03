"use client";

import { useState } from "react";
import type { FormEvent } from "react";
import { runApproval } from "./approval";
import { Field } from "./Field";
import { FormDialog } from "./dialogs";
import type { DialogStall } from "./dialogs";
import { Text } from "./text";

/**
 * Ask a manager for a PIN before a sensitive action (a discount over the limit, a void). The PIN is typed in a password field with
 * the numeric keypad and sent with `onApprove`; the server decides. The PIN is cleared when the dialog closes, after a refusal and
 * when `onApprove` throws. Password managers are told not to save or fill it (a PIN is not the user's password): the 1Password,
 * LastPass and Bitwarden opt-out attributes, `autocomplete="off"`, and no `name` attribute.
 */
export function ApprovalDialog({ open, title, description, pinLabel, requiredMessage, submitLabel, cancelLabel, onApprove, onClose, pending, error, fieldError, stall }: {
  open: boolean; title: string; description?: string; pinLabel: string; /** Shown when the PIN is empty. */ requiredMessage?: string; submitLabel: string; cancelLabel: string;
  onApprove: (pin: string) => void | Promise<unknown>; onClose: () => void; pending?: boolean; error?: string | null; fieldError?: string;
  /** After a minute without an answer: say so and let the dialog close (see FormDialog). */
  stall?: DialogStall;
}) {
  const [pin, setPin] = useState("");
  const [empty, setEmpty] = useState(false);
  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pin.trim() === "") { setEmpty(true); return; }
    setEmpty(false);
    await runApproval(pin, onApprove, () => setPin(""));
  }
  const close = () => { setPin(""); setEmpty(false); onClose(); };
  return (
    <FormDialog open={open} title={title} onClose={close} onSubmit={submit} pending={pending} error={error} submitLabel={submitLabel} cancelLabel={cancelLabel} stall={stall}>
      {description ? <Text>{description}</Text> : null}
      <Field
        label={pinLabel} type="password" inputMode="numeric" autoComplete="off" dir="ltr" value={pin} onChange={(e) => setPin(e.target.value)}
        error={fieldError ?? (empty ? requiredMessage : undefined)}
        data-1p-ignore="true" data-lpignore="true" data-bwignore="true" data-form-type="other"
      />
    </FormDialog>
  );
}
