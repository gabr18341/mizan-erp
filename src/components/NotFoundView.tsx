import { useTranslations } from "next-intl";
import { BrandLogo } from "./brand/BrandLogo";
import { NotFound } from "./ui/NotFound";

/**
 * The 404 page (app/not-found.tsx for any unknown address, [companyId]/not-found.tsx for notFound() inside a company). Rendered on the
 * server and reads no data, so it is the same for a signed-in or signed-out visitor. `inset`: inside the company shell, no logo.
 */
export function NotFoundView({ inset }: { inset?: boolean }) {
  const t = useTranslations("ui.notFound");
  const brand = useTranslations("brand");
  const messages = { eyebrow: t("eyebrow"), title: t("title"), body: t("body"), pathLabel: t("pathLabel"), home: t("home"), back: t("back") };
  return <NotFound messages={messages} logo={inset ? undefined : <BrandLogo label={brand("name")} />} inset={inset} />;
}
