"use client";

import type { FormEvent, ReactNode } from "react";
import { Button } from "./Button";
import { Dialog } from "./Dialog";
import { Form } from "./Form";
import { ErrorAlert } from "./Alert";
import { Row, Stack } from "./layout";

/** A pop-up form: title, the fields, an error line, and Save / Cancel. Closing and saving are the parent's; `pending` blocks a double submit. */
export function FormDialog({ open, title, onClose, onSubmit, pending, error, submitLabel, cancelLabel, wide, children }: {
  open: boolean; title: string; onClose: () => void; onSubmit: (e: FormEvent<HTMLFormElement>) => void; pending?: boolean; error?: string | null;
  submitLabel: string; cancelLabel: string; wide?: boolean; children: ReactNode;
}) {
  return (
    <Dialog open={open} onClose={onClose} title={title} closeLabel={cancelLabel} wide={wide}>
      <Form onSubmit={onSubmit}>
        <ErrorAlert error={error} />
        {children}
        <Row>
          <Button variant="primary" type="submit" disabled={pending}>{submitLabel}</Button>
          <Button onClick={onClose}>{cancelLabel}</Button>
        </Row>
      </Form>
    </Dialog>
  );
}

/** Ask before something that cannot be undone: what will happen (children), the confirm button and a way back. */
export function ConfirmDialog({ open, title, onClose, onConfirm, confirmLabel, cancelLabel, backLabel, pending, confirmDisabled, notices, children }: {
  open: boolean; title: string; onClose: () => void; onConfirm: () => void; confirmLabel: string; cancelLabel: string;
  /** Replaces "cancel" next to the confirm button with a step back (the bulk update goes back to its form). */
  backLabel?: string;
  pending?: boolean; confirmDisabled?: boolean;
  /** Alerts shown above the statement (errors, an unknown outcome). */
  notices?: ReactNode; children: ReactNode;
}) {
  return (
    <Dialog open={open} onClose={onClose} title={title} closeLabel={cancelLabel}>
      <Stack>
        {notices}
        {children}
        <Row>
          <Button variant="primary" onClick={onConfirm} disabled={pending || confirmDisabled}>{confirmLabel}</Button>
          <Button onClick={onClose} disabled={pending}>{backLabel ?? cancelLabel}</Button>
        </Row>
      </Stack>
    </Dialog>
  );
}
