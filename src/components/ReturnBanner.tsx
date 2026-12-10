import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";

/**
 * The way back (nav round N3, principle 2) on a page a fix link opened (FixAction adds `?return=` with the page the user left): «ارجع
 * إلى حيث كنت», only for a same-company relative path (safeReturnPath: never an open redirect). A server component: no client weight.
 */
export async function ReturnBanner({ companyId, searchParams }: { companyId: string; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [sp, t] = await Promise.all([searchParams, getTranslations("fix")]);
  const back = safeReturnPath(sp[RETURN_PARAM], companyId);
  return back ? <Alert tone="info" action={<Button href={back}>{t("returnBack")}</Button>}>{t("returnHint")}</Alert> : null;
}
