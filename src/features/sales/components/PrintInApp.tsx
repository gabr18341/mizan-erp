"use client";

import { useState } from "react";
import { Button } from "@/components/ui/Button";
import type { IconName } from "@/components/ui/Icon";
import { Link } from "@/components/ui/Link";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";
import { openPending } from "./wa-window";

/**
 * «اطبع» of a document whose paper has its own page inside the app (`href`: lib/print/in-app.ts printHref): the company's logo on it, no
 * public link made, nothing changed. It opens beside the document, inside the tap; a browser that refuses the window gets the link to tap.
 */
export function PrintInApp({ href, label, icon, disabled, testId }: { href: string; label: string; icon?: IconName; disabled?: boolean; testId?: string }) {
  const keep = useKeepBranch();
  const [refused, setRefused] = useState(false);
  const url = keep(href);
  return (
    <>
      <Button type="button" icon={icon} disabled={disabled} data-testid={testId}
        onClick={() => setRefused(!openPending().go(`${window.location.origin}${url}`))}>{label}</Button>
      {refused ? <Link href={url}>{label}</Link> : null}
    </>
  );
}
