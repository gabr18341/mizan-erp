"use client";

import { useLayoutEffect, useState } from "react";
import type { FormEvent, ReactNode } from "react";
import { Alert } from "./Alert";
import { runApproval } from "./approval";
import { Field } from "./Field";
import { FormDialog } from "./dialogs";
import type { DialogStall } from "./dialogs";
import { Text } from "./text";

/**
 * Ask a manager for a PIN before a sensitive action (a discount over the limit, a void). The PIN is typed in a password field with
 * the numeric keypad and sent with `onApprove`; the server decides. The PIN is cleared when the dialog closes, after a refusal,
 * when `onApprove` throws and when the page is hidden (Activity). Password managers are told not to save or fill it (a PIN is not the user's password): the 1Password,
 * LastPass and Bitwarden opt-out attributes, `autocomplete="off"`, and no `name` attribute.
 */
/** Who approves: one of the members who may (the server checks again). With no option, `emptyMessage` is shown and approving is off. */
export type ApproverChoice = { label: string; options: { value: string; label: string }[]; value: string; onChange: (value: string) => void; error?: string; emptyMessage?: string;
  /** what fixes "no one may approve" (nav N3, C26): the owner's roles page, or who can */
  emptyAction?: ReactNode };

export function ApprovalDialog({ open, title, description, pinLabel, requiredMessage, submitLabel, cancelLabel, onApprove, onClose, pending, error, fieldError, stall, approver, pinHelp, children }: {
  open: boolean; title: string; description?: string; pinLabel: string; /** Shown when the PIN is empty. */ requiredMessage?: string; submitLabel: string; cancelLabel: string;
  onApprove: (pin: string) => void | Promise<unknown>; onClose: () => void; pending?: boolean; error?: string | null; fieldError?: string;
  /** After a minute without an answer: say so and let the dialog close (see FormDialog). */
  stall?: DialogStall;
  /** The approver to ask (stock documents: a member with inventory.adjust over the branch). */
  approver?: ApproverChoice;
  /** What is being approved (the lines of a write-off, the short lines of a transfer), shown before the PIN. */
  children?: ReactNode;
  /** Shown under the PIN field: where a missing approval PIN is set (a link with the way back). */
  pinHelp?: ReactNode;
}) {
  const [pin, setPin] = useState("");
  const [empty, setEmpty] = useState(false);
  // Next keeps a visited page alive but hidden (Activity) and runs its effect cleanups: the dialog closes quietly (Dialog) and the typed
  // PIN must not wait in memory to be shown again on Back (final fix wave, UI M-5). A layout effect, so it is cleared before the page hides.
  useLayoutEffect(() => () => { setPin(""); setEmpty(false); }, []);
  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pin.trim() === "") { setEmpty(true); return; }
    setEmpty(false);
    await runApproval(pin, onApprove, () => setPin(""));
  }
  const close = () => { setPin(""); setEmpty(false); onClose(); };
  return (
    <FormDialog open={open} title={title} onClose={close} onSubmit={submit} pending={pending} error={error} submitLabel={submitLabel} cancelLabel={cancelLabel} stall={stall}
      wide={children !== undefined} submitDisabled={approver !== undefined && approver.options.length === 0}>
      {description ? <Text>{description}</Text> : null}
      {children}
      {approver && approver.options.length === 0 && approver.emptyMessage ? <Alert tone="warning" action={approver.emptyAction}>{approver.emptyMessage}</Alert> : null}
      {approver && approver.options.length > 0 ? (
        <Field as="select" label={approver.label} value={approver.value} onChange={(e) => approver.onChange(e.target.value)} error={approver.error}>
          {approver.options.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
        </Field>
      ) : null}
      <Field
        label={pinLabel} type="password" inputMode="numeric" autoComplete="off" dir="ltr" value={pin} onChange={(e) => setPin(e.target.value)}
        error={fieldError ?? (empty ? requiredMessage : undefined)}
        data-1p-ignore="true" data-lpignore="true" data-bwignore="true" data-form-type="other"
      />
      {pinHelp}
    </FormDialog>
  );
}
