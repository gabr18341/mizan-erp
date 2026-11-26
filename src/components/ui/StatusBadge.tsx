import type { ReactNode } from "react";

type Tone = "posted" | "draft" | "cancelled" | "neutral";

/** Dot + colour + word together, never colour alone. */
export function StatusBadge({ tone = "neutral", children }: { tone?: Tone; children: ReactNode }) {
  return <span className={`mz-badge mz-badge--${tone}`}>{children}</span>;
}
