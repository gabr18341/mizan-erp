"use client";

import { useTranslations } from "next-intl";
import { usePathname, useSearchParams } from "next/navigation";
import { useContext } from "react";
import type { ActionResult } from "@/lib/actions/result";
import { openRateDialog } from "@/lib/nav/rate-dialog";
import { canFix, fixHref, fixOf, inWholeList } from "@/lib/nav/fix-links";
import { twoStepHref } from "@/lib/actions/two-step";
import type { FixRef } from "@/lib/nav/fix-links";
import { FixBack, FixScope } from "@/lib/nav/fix-scope";
import { Button } from "./Button";
import { Text } from "./text";
import { carryBranch, hrefWithBranch } from "@/lib/branch/current-branch";

/**
 * The action of a message that sends the user elsewhere (nav round N3, principle 1): «أضف خزينة», «أعد فتح الفترة», «أدخل سعر الدولار»…
 * to the page that fixes it, coming back here after (`?return=`, principle 2; built from the router's path and query, so the server's
 * HTML and the browser agree). A member who cannot do it there is told who can instead of a dead link. `fix` names it; or `refusal`:
 * the server's answer the message says (its code and detail travel with the error), and its fix is worked out here. Outside the app
 * shell (no FixScope) it shows nothing. Loaded on demand through FixLink.
 */
export function FixAction({ fix, refusal }: { fix?: FixRef | null; refusal?: ActionResult<unknown> | null }) {
  const t = useTranslations("fix");
  const scope = useContext(FixScope);
  const path = usePathname();
  const query = useSearchParams().toString();
  const back = useContext(FixBack);
  // T005 Task 13b: no second step in this session (the platform admin pages, outside the app shell): the code page, and back here
  if (!fix && refusal && !refusal.ok && refusal.code === "MFA_REQUIRED") {
    return <Button variant="ghost" href={twoStepHref(query ? `${path}?${query}` : path)}>{t("twoStep.label")}</Button>;
  }
  const ref = fix ?? fixOf(refusal);
  if (!scope || !ref) return null;
  if (!canFix(scope, ref.id)) return t.has(`${ref.id}.who`) ? <Text variant="meta">{t(`${ref.id}.who`)}</Text> : null;
  const href = fixHref(scope.companyId, ref, back ?? (query ? `${path}?${query}` : path));
  if (href === null) return null; // no page to fix it yet: the sentence says who does it
  return href === ""
    ? <Button type="button" variant="ghost" onClick={openRateDialog}>{t(`${ref.id}.label`)}</Button>
    : <Button variant="ghost" href={inWholeList(ref.id) ? hrefWithBranch(href, null) : carryBranch(href, query)}>{t(`${ref.id}.label`)}</Button>;
}
