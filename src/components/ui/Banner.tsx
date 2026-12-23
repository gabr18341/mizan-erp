import type { ReactNode } from "react";

/**
 * Full-width notice: one human sentence plus an optional action. Errors are announced, never auto-dismissed. `noPrint`: a notice to the person at
 * the screen (the shell's), never on paper, by the style sheet alone: Ctrl+P before the page's code runs prints without it too.
 */
export function Banner({
  tone = "info",
  action,
  noPrint = false,
  children,
}: {
  tone?: "warn" | "error" | "info" | "success";
  action?: ReactNode;
  noPrint?: boolean;
  children: ReactNode;
}) {
  return (
    <div className={`mz-banner mz-banner--${tone}${noPrint ? " mz-no-print" : ""}`} role={tone === "error" ? "alert" : "status"}>
      <span>{children}</span>
      {action}
    </div>
  );
}
