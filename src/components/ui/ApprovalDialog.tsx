"use client";

import { useState } from "react";
import type { FormEvent } from "react";
import { FormDialog } from "./dialogs";
import { Text } from "./text";
import { Field } from "./Field";

/**
 * Ask a manager for a PIN before a sensitive action (a discount over the limit, a void). The PIN is typed in a password field with
 * the numeric keypad and sent with `onApprove`; the server decides. The PIN is cleared when the dialog closes and after a refusal.
 */
export function ApprovalDialog({ open, title, description, pinLabel, submitLabel, cancelLabel, onApprove, onClose, pending, error, fieldError }: {
  open: boolean; title: string; description?: string; pinLabel: string; submitLabel: string; cancelLabel: string;
  onApprove: (pin: string) => void | Promise<unknown>; onClose: () => void; pending?: boolean; error?: string | null; fieldError?: string;
}) {
  const [pin, setPin] = useState("");
  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pin.trim() === "") return;
    await onApprove(pin);
    setPin("");
  }
  const close = () => { setPin(""); onClose(); };
  return (
    <FormDialog open={open} title={title} onClose={close} onSubmit={submit} pending={pending} error={error} submitLabel={submitLabel} cancelLabel={cancelLabel}>
      {description ? <Text>{description}</Text> : null}
      <Field label={pinLabel} type="password" inputMode="numeric" autoComplete="one-time-code" dir="ltr" value={pin} onChange={(e) => setPin(e.target.value)} error={fieldError} required />
    </FormDialog>
  );
}
