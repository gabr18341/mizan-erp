"use client";

import { useTranslations } from "next-intl";
import { useEffect } from "react";
import type { ReactNode } from "react";
import { Alert } from "./Alert";

/**
 * «مسجّل من قبل، ولم يُسجَّل مرة أخرى» on the page a repeated create moved to (?saved=again). True of that press alone: the parameters leave the
 * address at once without the page being read again, so the first save here (every save reads the page again) or a reload takes the line away.
 */
export function SavedBefore({ children }: { children?: ReactNode }) {
  const te = useTranslations("errors");
  useEffect(() => {
    const at = new URLSearchParams(window.location.search);
    if (at.get("saved") !== "again") return;
    at.delete("saved");
    at.delete("similar");
    const rest = at.toString();
    window.history.replaceState(null, "", rest ? `${window.location.pathname}?${rest}` : window.location.pathname);
  }, []);
  return <>
    <Alert tone="info">{te("recorded.before")}</Alert>
    {children ? <Alert tone="warning">{children}</Alert> : null}
  </>;
}
