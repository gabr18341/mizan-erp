import type { ReactNode } from "react";
import { Banner } from "./Banner";

const TONE = { info: "info", success: "success", warning: "warn", error: "error" } as const;

/**
 * One component for every message to the user: information, success, warning and error (announced to screen readers).
 * The sentence comes from i18n; an optional `action` (a link or button) sits after it.
 */
export function Alert({ tone = "info", action, children }: { tone?: keyof typeof TONE; action?: ReactNode; children: ReactNode }) {
  return <Banner tone={TONE[tone]} action={action}>{children}</Banner>;
}

/** The form-level error line: shows nothing when there is no error (pass `useActionForm().error`). */
export function ErrorAlert({ error }: { error?: string | null }) {
  return error ? <Alert tone="error">{error}</Alert> : null;
}
