import { useTranslations } from "next-intl";
import { Card } from "@/components/ui/Card";
import { Eyebrow } from "@/components/ui/Eyebrow";

// Empty dashboard; T004 fills it with the owner's three numbers.
export function DashboardEmpty({ companyName }: { companyName: string }) {
  const t = useTranslations("dashboard");
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("greeting")}</h1>
        <p className="mz-body">{t("intro", { company: companyName })}</p>
      </div>
      <Card tone="ice">
        <h2 className="mz-h-feature">{t("emptyTitle")}</h2>
        <p className="mz-body">{t("emptyBody")}</p>
      </Card>
    </div>
  );
}
