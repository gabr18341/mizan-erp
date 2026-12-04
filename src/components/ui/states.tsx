import type { ReactNode, Ref } from "react";
import { Stack } from "./layout";
import { Text } from "./text";

/** Nothing to show yet: one sentence and, optionally, what to do next (a button). */
export function EmptyState({ children, action }: { children: ReactNode; action?: ReactNode }) {
  return (
    <Stack>
      <Text>{children}</Text>
      {action}
    </Stack>
  );
}

/**
 * A polite status line that stays in the page: a message put into it later is announced once (a status inserted together with its
 * text is not reliably announced). Keep it mounted where the message belongs, outside anything that remounts; empty, it takes no room.
 */
export function LiveStatus({ children, statusRef, focusable }: {
  children?: ReactNode;
  /** The line itself, for a parent that scrolls it into view or focuses it. */
  statusRef?: Ref<HTMLParagraphElement>;
  /** It can take focus from a script (tabIndex -1), never from Tab: on a touch screen focus goes here instead of a text box. */
  focusable?: boolean;
}) {
  return <p ref={statusRef} className="mz-body mz-live" role="status" aria-live="polite" tabIndex={focusable ? -1 : undefined}>{children}</p>;
}

/** Work in progress, announced politely. */
export function LoadingState({ children }: { children: ReactNode }) {
  return <p className="mz-body" role="status">{children}</p>;
}
