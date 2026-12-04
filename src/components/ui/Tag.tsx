import type { ReactNode } from "react";

/** Small label next to a name (weighed, branch price, default). Not a status: use StatusBadge for that. */
export function Tag({ children }: { children: ReactNode }) {
  return <span className="mz-tag">{children}</span>;
}
