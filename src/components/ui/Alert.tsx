import type { ReactNode } from "react";
import { Banner } from "./Banner";
import type { ActionResult } from "@/lib/actions/result";
import { FixLink } from "./FixLink";

const TONE = { info: "info", success: "success", warning: "warn", error: "error" } as const;

/**
 * One component for every message to the user: information, success, warning and error (announced to screen readers).
 * The sentence comes from i18n; an optional `action` (a link or button) sits after it.
 */
export function Alert({ tone = "info", action, children }: { tone?: keyof typeof TONE; action?: ReactNode; children: ReactNode }) {
  return <Banner tone={TONE[tone]} action={action}>{children}</Banner>;
}

/**
 * The form-level error line: shows nothing when there is no error (pass `useActionForm().error`). A refusal that sends the user
 * elsewhere (a closed period, no dollar rate, no box…) carries its action (FixAction, nav round N3): pass the server's answer
 * as `refusal` (useActionForm().refusal), so the action travels with the error.
 */
export function ErrorAlert({ error, refusal }: { error?: string | null; refusal?: ActionResult<unknown> | null }) {
  return error ? <Alert tone="error" action={<FixLink refusal={refusal} />}>{error}</Alert> : null;
}
