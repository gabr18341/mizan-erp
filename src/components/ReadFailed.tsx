import { useTranslations } from "next-intl";
import { PageState } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";

/** A part of a page that could not be read, where it would be; `href` (the page itself) reads it again. It says nothing of what was done: it may stand after an operation that succeeded. */
export function ReadFailed({ href }: { href: string }) {
  const t = useTranslations("error");
  return <PageState tone="error" action={<Button href={href}>{t("retry")}</Button>}>{t("part")}</PageState>;
}
