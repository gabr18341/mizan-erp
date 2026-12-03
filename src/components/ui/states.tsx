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

/** Work in progress, announced politely. */
export function LoadingState({ children }: { children: ReactNode }) {
  return <p className="mz-body" role="status">{children}</p>;
}
