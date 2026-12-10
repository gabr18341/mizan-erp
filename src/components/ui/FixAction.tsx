"use client";

import { useTranslations } from "next-intl";
import { useContext } from "react";
import { openRateDialog } from "@/lib/nav/rate-dialog";
import { canFix, fixHref, fixOf } from "@/lib/nav/fix-links";
import { notedResult } from "@/lib/nav/fix-note";
import type { FixRef } from "@/lib/nav/fix-links";
import { FixScope } from "@/lib/nav/fix-scope";
import { Button } from "./Button";
import { Text } from "./text";

/**
 * The action of a message that sends the user elsewhere (nav round N3, principle 1): «أضف خزينة», «الفترات المالية», «أدخل سعر
 * الدولار»… to the page that fixes it, coming back here after (`?return=`, principle 2). A member who cannot do it there is told who
 * can instead of a dead link. `fix` names it; or `message`: the sentence of a refusal the error hook noted (its fix is worked out
 * here). Outside the app shell (no FixScope) it shows nothing. Pages load it lazily (FixLink): only when a message is on screen.
 */
export function FixAction({ fix, message }: { fix?: FixRef | null; message?: string | null }) {
  const t = useTranslations("fix");
  const scope = useContext(FixScope);
  const ref = fix ?? fixOf(notedResult(message));
  if (!scope || !ref) return null;
  if (!canFix(scope.can, ref.id)) return t.has(`${ref.id}.who`) ? <Text variant="meta">{t(`${ref.id}.who`)}</Text> : null;
  const href = fixHref(scope.companyId, ref, typeof window === "undefined" ? null : window.location.pathname + window.location.search);
  if (href === null) return null; // no page to fix it yet: the sentence says who does it
  return href === ""
    ? <Button type="button" variant="ghost" onClick={openRateDialog}>{t(`${ref.id}.label`)}</Button>
    : <Button variant="ghost" href={href}>{t(`${ref.id}.label`)}</Button>;
}
