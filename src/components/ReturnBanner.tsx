import { getTranslations } from "next-intl/server";
import type { ReactNode } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { NoPrint, Stack } from "@/components/ui/layout";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";

type Sp = Record<string, string | string[] | undefined>;

/**
 * The way back (nav round N3, principle 2) on a page a fix link opened (FixAction adds `?return=` with the page the user left): «ارجع
 * إلى حيث كنت», only for a same-company relative path (safeReturnPath: never an open redirect). A server component: no client weight.
 * Pages that move on after their action (a new document → its page) carry `return` along (carryReturn), so the way back is still
 * offered once the fix is done.
 */
export async function ReturnBanner({ companyId, searchParams }: { companyId: string; searchParams: Promise<Sp> | Sp }) {
  const [sp, t] = await Promise.all([searchParams, getTranslations("fix")]);
  const back = safeReturnPath(sp[RETURN_PARAM], companyId);
  return back ? <NoPrint><Alert tone="info" action={<Button href={back}>{t("returnBack")}</Button>}>{t("returnHint")}</Alert></NoPrint> : null;
}

/** A page's content with the way back above it (when the page was opened by a fix link). */
export function WithReturn({ companyId, sp, children }: { companyId: string; sp: Sp; children: ReactNode }) {
  if (!safeReturnPath(sp[RETURN_PARAM], companyId)) return children;
  return <Stack gap="lg"><ReturnBanner companyId={companyId} searchParams={sp} />{children}</Stack>;
}
