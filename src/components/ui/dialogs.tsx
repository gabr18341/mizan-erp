"use client";

import type { FormEvent, ReactNode } from "react";
import { ErrorAlert } from "./Alert";
import { Button } from "./Button";
import { Dialog } from "./Dialog";
import { Field } from "./Field";
import { Form } from "./Form";
import { Row, Stack } from "./layout";

/**
 * A pop-up form: title, the fields, an error line, and Save / Cancel. While `pending` the submit button is busy and the dialog
 * cannot be dismissed (header button, Cancel and Escape are off), so nobody walks away from a save in flight.
 */
export function FormDialog({ open, title, onClose, onSubmit, pending, error, submitLabel, cancelLabel, wide, children }: {
  open: boolean; title: string; onClose: () => void; onSubmit: (e: FormEvent<HTMLFormElement>) => void; pending?: boolean; error?: string | null;
  submitLabel: string; cancelLabel: string; wide?: boolean; children: ReactNode;
}) {
  return (
    <Dialog open={open} onClose={onClose} title={title} closeLabel={cancelLabel} wide={wide} dismissible={!pending}>
      <Form onSubmit={onSubmit}>
        <ErrorAlert error={error} />
        {children}
        <Row>
          <Button variant="primary" type="submit" pending={pending}>{submitLabel}</Button>
          <Button onClick={onClose} disabled={pending}>{cancelLabel}</Button>
        </Row>
      </Form>
    </Dialog>
  );
}

/** A reason the person must give before confirming (a reversal, a write-off). Whitespace does not count. */
export type ConfirmReason = { label: string; value: string; onChange: (value: string) => void; required?: boolean; error?: string; hint?: string };

/**
 * Ask before something that cannot be undone: what will happen (children), the confirm button and a way back. `tone="danger"` styles
 * the confirm button as destructive; `reason` adds a required text field and keeps the confirm button off until it is filled. While
 * `pending` the dialog cannot be dismissed and neither button can be pressed again.
 */
export function ConfirmDialog({ open, title, onClose, onConfirm, confirmLabel, cancelLabel, backLabel, pending, confirmDisabled, tone = "default", reason, notices, children }: {
  open: boolean; title: string; onClose: () => void; onConfirm: () => void; confirmLabel: string; cancelLabel: string;
  /** Replaces "cancel" next to the confirm button with a step back (the bulk update goes back to its form). */
  backLabel?: string;
  pending?: boolean; confirmDisabled?: boolean; tone?: "default" | "danger"; reason?: ConfirmReason;
  /** Alerts shown above the statement (errors, an unknown outcome). */
  notices?: ReactNode; children: ReactNode;
}) {
  const missingReason = reason?.required === true && reason.value.trim() === "";
  return (
    <Dialog open={open} onClose={onClose} title={title} closeLabel={cancelLabel} dismissible={!pending}>
      <Stack>
        {notices}
        {children}
        {reason ? <Field as="textarea" label={reason.label} value={reason.value} onChange={(e) => reason.onChange(e.target.value)} error={reason.error} hint={reason.hint} required={reason.required} rows={3} /> : null}
        <Row>
          <Button variant={tone === "danger" ? "danger" : "primary"} onClick={onConfirm} pending={pending} disabled={confirmDisabled || missingReason}>{confirmLabel}</Button>
          <Button onClick={onClose} disabled={pending}>{backLabel ?? cancelLabel}</Button>
        </Row>
      </Stack>
    </Dialog>
  );
}
