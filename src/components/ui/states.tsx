import type { ReactNode } from "react";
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
export function LiveStatus({ children }: { children?: ReactNode }) {
  return <p className="mz-body mz-live" role="status" aria-live="polite">{children}</p>;
}

/** Work in progress, announced politely. */
export function LoadingState({ children }: { children: ReactNode }) {
  return <p className="mz-body" role="status">{children}</p>;
}
