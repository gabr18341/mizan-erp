import type { ReactNode } from "react";
import { Banner } from "./Banner";

const TONE = { info: "info", success: "success", warning: "warn", error: "error" } as const;

/**
 * A lasting state of the page, where it is (information, a warning, a page that could not be read). What an operation did or refused is not
 * said here: useNotify() and ErrorAlert (T014-2). The sentence comes from i18n; an optional `action` (a link or button) sits after it.
 */
export function Alert({ tone = "info", action, children }: { tone?: keyof typeof TONE; action?: ReactNode; children: ReactNode }) {
  return <Banner tone={TONE[tone]} action={action}>{children}</Banner>;
}

/**
 * What the page itself is or could not do, in red or green where it is drawn: a list that could not be read, a file with wrong lines, a check
 * that passed. It has a name of its own because what an OPERATION did or refused is never said in place (T014-2; the lint rule
 * `mizan/messages` refuses `Alert` and `Banner` in these tones): useNotify(), ErrorAlert, FieldError.
 */
export function PageState(props: { tone: keyof typeof TONE; action?: ReactNode; children: ReactNode }) {
  return <Alert {...props} />;
}

// the general error of an operation, and a warning it left in the screen's state: a note on a page, a line in a dialog
export { ErrorAlert, FieldError, WarningAlert } from "./Raised";
