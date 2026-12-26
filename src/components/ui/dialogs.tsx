"use client";

import type { ActionResult } from "@/lib/actions/result";
import type { FormEvent, ReactNode } from "react";
import { Alert, ErrorAlert } from "./Alert";
import { Button } from "./Button";
import { Dialog } from "./Dialog";
import type { DialogTone } from "./Dialog";
import { Field } from "./Field";
import { Form } from "./Form";
import { Row, Stack } from "./layout";
import { dialogLocked } from "./dialog-model";
import { usePendingStall } from "./use-pending-stall";

/**
 * What a dialog does when its request never answers (m3-5): after `afterMs` (default one minute) it shows `message` (useUiMessages()
 * .stalled), becomes closable again, and calls `onStalled` so the caller can mark the outcome as unknown (and refuse a blind retry).
 */
export type DialogStall = { message: string; onStalled?: () => void; afterMs?: number };

/**
 * A pop-up form: title, the fields, an error line, and Save / Cancel. While `pending` the submit button is busy and the dialog
 * cannot be dismissed (header button, Cancel and Escape are off), so nobody walks away from a save in flight. With `stall`, a request
 * that has not answered after a minute is reported and the dialog can be closed (the submit stays busy).
 */
export function FormDialog({ open, title, onClose, onSubmit, pending, error, refusal, submitLabel, cancelLabel, wide, stall, submitDisabled, tone, description, headerClose = true, escapeCloses = true, children }: {
  open: boolean; title: string; onClose: () => void; onSubmit: (e: FormEvent<HTMLFormElement>) => void; pending?: boolean; error?: string | null;
  /** the server's refusal the error says: its fix action (nav N3) */
  refusal?: ActionResult<unknown> | null;
  submitLabel: string; cancelLabel: string; wide?: boolean; stall?: DialogStall;
  /** The form cannot be sent yet (nobody can approve): the submit button is off. */
  submitDisabled?: boolean;
  /** Optional colour and icon (Dialog `tone`); a plain form needs none. */
  tone?: DialogTone; description?: string;
  /** false: the footer's cancel is the only one (no second «إلغاء» in the header; the first field takes the focus) */
  headerClose?: boolean;
  /** false: Escape does not close it (a cancel with a consequence, as the till's open-shift form whose cancel is the hand-over) */
  escapeCloses?: boolean;
  children: ReactNode;
}) {
  const stalled = usePendingStall(!!pending && !!stall, stall?.onStalled, stall?.afterMs);
  const locked = dialogLocked(!!pending, stalled);
  return (
    <Dialog open={open} onClose={onClose} title={title} closeLabel={cancelLabel} wide={wide} dismissible={!locked && escapeCloses} tone={tone}
      description={description} closeButton={headerClose}>
      <Form onSubmit={onSubmit}>
        {stalled && stall ? <Alert tone="warning">{stall.message}</Alert> : null}
        <ErrorAlert error={error} refusal={refusal} />
        {children}
        <Row>
          <Button variant={tone === "danger" ? "danger" : "primary"} type="submit" pending={pending} disabled={submitDisabled}>{submitLabel}</Button>
          <Button onClick={onClose} disabled={locked}>{cancelLabel}</Button>
        </Row>
      </Form>
    </Dialog>
  );
}

/** A reason the person must give before confirming (a reversal, a write-off). Whitespace does not count. */
export type ConfirmReason = { label: string; value: string; onChange: (value: string) => void; required?: boolean; error?: string; hint?: string; maxLength?: number };

/**
 * Ask before something that cannot be undone: what will happen (children), the confirm button and a way back. The tone gives the
 * dialog its colour and icon: a question (default), `warning` (amber, it can be undone but has a consequence), `danger` (red, it
 * cannot be undone; the confirm button is destructive), `success` or `info`. `reason` adds a required text field and keeps the confirm button off until it is filled. While
 * `pending` the dialog cannot be dismissed and neither button can be pressed again.
 */
export function ConfirmDialog({ open, title, onClose, onConfirm, confirmLabel, cancelLabel, backLabel, pending, confirmDisabled, tone = "default", description, reason, notices, stall, children }: {
  open: boolean; title: string; onClose: () => void; onConfirm: () => void; confirmLabel: string; cancelLabel: string;
  /** Replaces "cancel" next to the confirm button with a step back (the bulk update goes back to its form). */
  backLabel?: string;
  pending?: boolean; confirmDisabled?: boolean; tone?: "default" | DialogTone; description?: string; reason?: ConfirmReason;
  /** Alerts shown above the statement (errors, an unknown outcome). */
  notices?: ReactNode;
  /** See FormDialog: after a minute without an answer the dialog says so and can be closed. */
  stall?: DialogStall; children: ReactNode;
}) {
  const missingReason = reason?.required === true && reason.value.trim() === "";
  const stalled = usePendingStall(!!pending && !!stall, stall?.onStalled, stall?.afterMs);
  const locked = dialogLocked(!!pending, stalled);
  return (
    <Dialog open={open} onClose={onClose} title={title} closeLabel={cancelLabel} dismissible={!locked} tone={tone === "default" ? "confirm" : tone} description={description}>
      <Stack>
        {stalled && stall ? <Alert tone="warning">{stall.message}</Alert> : null}
        {notices}
        {children}
        {reason ? <Field as="textarea" label={reason.label} value={reason.value} onChange={(e) => reason.onChange(e.target.value)} error={reason.error} hint={reason.hint} required={reason.required} maxLength={reason.maxLength} rows={3} /> : null}
        <Row>
          <Button variant={tone === "danger" ? "danger" : "primary"} onClick={onConfirm} pending={pending} disabled={confirmDisabled || missingReason}>{confirmLabel}</Button>
          <Button onClick={onClose} disabled={locked}>{backLabel ?? cancelLabel}</Button>
        </Row>
      </Stack>
    </Dialog>
  );
}
