import type { ReactNode } from "react";

/** Technical label above a heading. `code` isolates a Latin document number or code inside Arabic text. */
export function Eyebrow({ children, code }: { children: ReactNode; code?: boolean }) {
  return <span className="mz-eyebrow">{code ? <bdi dir="ltr">{children}</bdi> : children}</span>;
}
