import type { ReactNode } from "react";
import { Alert } from "./Alert";
import { Card } from "./Card";
import { Stack } from "./layout";
import { Heading, Text } from "./text";

/**
 * What a section shows instead of data the member may not see (cost, for example): what is hidden and why. It never receives the
 * data; the server must not send it (see the cost-confidentiality rule).
 */
export function Restricted({ title, children }: { title: string; children: ReactNode }) {
  return (
    <Card tone="ice" role="note" aria-label={title}>
      <Stack>
        <Heading>{title}</Heading>
        <Text>{children}</Text>
      </Stack>
    </Card>
  );
}

/**
 * The warnings an RPC returned. `null` means the answer was replayed (the same request id again) and the warnings are not available:
 * that is said, not shown as "no warnings". An empty list or `undefined` shows nothing.
 */
export function Warnings({ warnings, unavailable }: { warnings?: { code: string; message: string }[] | null; unavailable: string }) {
  if (warnings === null) return <Alert tone="info">{unavailable}</Alert>;
  if (!warnings || warnings.length === 0) return null;
  return (
    <Stack>
      {warnings.map((w) => <Alert key={w.code} tone="warning">{w.message}</Alert>)}
    </Stack>
  );
}
