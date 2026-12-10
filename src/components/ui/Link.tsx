import NextLink from "next/link";
import type { ReactNode } from "react";

/** Text link. `tap` gives it a 44 px touch target (a link on its own line). For a link that looks like a button use `Button href`. */
export function Link({ href, tap, onClick, newTab, children }: { href: string; tap?: boolean; onClick?: () => void;
  /** opens in a new tab (a page that must keep its own state, e.g. the till) */ newTab?: boolean; children: ReactNode }) {
  return <NextLink className={tap ? "mz-link mz-link--tap" : "mz-link"} href={href} onClick={onClick}
    {...(newTab ? { target: "_blank", rel: "noopener noreferrer" } : {})}>{children}</NextLink>;
}
