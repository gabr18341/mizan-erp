import type { ReactNode } from "react";

/**
 * A link to a file (CSV, PDF export). A plain anchor with `download`, never `next/link`, so the router does not prefetch or
 * client-navigate to an export route. `variant="button"` gives it the look of a button.
 */
export function DownloadLink({ href, filename, variant = "link", children }: { href: string; filename?: string; variant?: "link" | "button"; children: ReactNode }) {
  return <a className={variant === "button" ? "mz-btn" : "mz-link"} href={href} download={filename ?? ""}>{children}</a>;
}
