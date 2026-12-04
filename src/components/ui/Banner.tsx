import type { ReactNode } from "react";

/** Full-width notice: one human sentence plus an optional action. Errors are announced, never auto-dismissed. */
export function Banner({
  tone = "info",
  action,
  children,
}: {
  tone?: "warn" | "error" | "info" | "success";
  action?: ReactNode;
  children: ReactNode;
}) {
  return (
    <div className={`mz-banner mz-banner--${tone}`} role={tone === "error" ? "alert" : "status"}>
      <span>{children}</span>
      {action}
    </div>
  );
}
