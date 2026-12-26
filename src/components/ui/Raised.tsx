"use client";

import { useTranslations } from "next-intl";
import { createContext, useContext, useEffect, useId, useRef } from "react";
import type { ReactNode } from "react";
import type { ActionResult } from "@/lib/actions/result";
import { saidOf } from "@/lib/hooks/useErrorState";
import { useInScope } from "@/lib/hooks/useNotify";
import { Banner } from "./Banner";
import { FixLink } from "./FixLink";
import { amend, isClosed, push, remove } from "./notify-store";

/** true inside an open Dialog: what its form has to say is said in it, never behind it */
export const InDialog = createContext(false);

/** A field, a line of a table or a group that says it is wrong. */
export const WRONG = '[aria-invalid="true"], [data-wrong], .mz-field--error, .mz-roll__row--error, .mz-table__error';

/** The form around a message: moves to its first wrong field after a press that saves, and says whether it did (Form). */
export const FormMoves = createContext<(() => boolean) | null>(null);

/** said this lately: a second commit of the same answer does not say it twice */
const JUST_MS = 1000;

/**
 * What a form's state has to say as long as it stands: in a dialog a banner where it is drawn; on a page a note of the notification centre,
 * which leaves with the state or with the page. `of` = the answer it says. A new failure in the state of the screen that draws it
 * (useErrorState, useActionMutation) says it again, though the sentence is the same and the person had closed it.
 */
export function Raised({ kind, of, action, testId, silent, children }: {
  kind: "error" | "warning"; of: unknown; action?: ReactNode; testId?: string;
  /** asked when it would be raised: true = the page has just shown it another way */
  silent?: () => boolean;
  children: ReactNode;
}) {
  const inside = useContext(InDialog);
  const inScope = useInScope();
  const key = useId();
  const said = typeof children === "string" ? children : null;
  const at = useRef(0);
  const raise = () => {
    at.current = Date.now();
    if (silent?.()) remove(key);
    else push({ kind, text: children, key, bound: true, action: inScope(action), testId });
  };
  useEffect(() => {
    if (inside) return;
    saidOf(said, of, null);
    raise();
    return () => remove(key);
    // what it holds is kept up to date below, without saying it again
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [inside, kind, key, of, said]);
  useEffect(() => {
    if (inside) return;
    saidOf(said, of, () => { if (Date.now() - at.current > JUST_MS || isClosed(key)) raise(); });
    if (silent?.()) remove(key); // the marks came a render later, and the form has moved to one
    else amend(key, { text: children, action: inScope(action) });
  });
  return inside ? <Banner noPrint tone={kind === "error" ? "error" : "warn"} action={action}>{testId ? <span data-testid={testId}>{children}</span> : children}</Banner> : null;
}

/**
 * The general error of an operation: shows nothing when there is none (pass `useActionForm().error`). On a page it is a red note, in a dialog
 * a line of the dialog. A refusal that sends the user elsewhere (a closed period, no dollar rate, no box…) carries its action (FixAction, nav
 * round N3): pass the server's answer as `refusal`, or an `action` of the screen's own. «Check the marked fields» is not said when the form
 * around it has just moved to a marked field; marks anywhere else do not count.
 */
export function ErrorAlert({ error, refusal, action, testId }: { error?: string | null; refusal?: ActionResult<unknown> | null; action?: ReactNode; testId?: string }) {
  const inside = useContext(InDialog);
  if (!error) return null;
  const say = { kind: "error", of: refusal, testId, action: action ?? (refusal ? <FixLink refusal={refusal} /> : undefined), children: error } as const;
  return inside ? <Raised {...say} /> : <OnPage {...say} />;
}
function OnPage(say: Parameters<typeof Raised>[0]) {
  const te = useTranslations("errors");
  const moves = useContext(FormMoves);
  return <Raised {...say} silent={() => say.children === te("VALIDATION_FAILED") && !!moves?.()} />;
}

/** A warning about what an operation did or met, held in the screen's state: an orange note while it is drawn; in a dialog a line of the dialog. */
export function WarningAlert({ action, testId, children }: { action?: ReactNode; testId?: string; children: ReactNode }) {
  return <Raised kind="warning" of={null} action={action} testId={testId}>{children}</Raised>;
}

/** What is wrong with a group of controls that has no field of its own to say it (the branches of a customer, the payments of a sale): said at
 *  the group, and the form moves to it as to a wrong field. */
export function FieldError({ action, children }: { action?: ReactNode; children: ReactNode }) {
  return children ? <div tabIndex={-1} data-wrong className="mz-field-error"><Banner tone="error" action={action}>{children}</Banner></div> : null;
}
