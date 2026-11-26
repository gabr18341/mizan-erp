import type { HTMLAttributes } from "react";

/** The sheet: paper (work content), ice (calm narrative), nile (one closing figure per screen). No shadows. */
export function Card({ tone, className, ...rest }: HTMLAttributes<HTMLElement> & { tone?: "ice" | "nile" }) {
  const cls = ["mz-card", tone ? `mz-card--${tone}` : "", className ?? ""].filter(Boolean).join(" ");
  return <section className={cls} {...rest} />;
}
