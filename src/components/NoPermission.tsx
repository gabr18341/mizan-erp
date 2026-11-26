import { useTranslations } from "next-intl";
import { Button } from "./ui/Button";
import { Card } from "./ui/Card";

/** Shown for another company's id or a page the role may not open. Deliberately renders no data. */
export function NoPermission() {
  const t = useTranslations("noPermission");
  return (
    <Card>
      <div className="mz-stack">
        <h1 className="mz-h-page">{t("title")}</h1>
        <p className="mz-body">{t("body")}</p>
        <div>
          <Button variant="primary" href="/">
            {t("home")}
          </Button>
        </div>
      </div>
    </Card>
  );
}
