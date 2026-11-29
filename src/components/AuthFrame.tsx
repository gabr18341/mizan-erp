import { useTranslations } from "next-intl";
import type { ReactNode } from "react";
import { BrandLogo } from "./brand/BrandLogo";
import { LocaleToggle } from "./LocaleToggle";

/** Centered column for login, signup, invite and onboarding, under the Mizan logo. */
export function AuthFrame({ children }: { children: ReactNode }) {
  const t = useTranslations("brand");
  return (
    <main className="mz-auth">
      <div className="mz-auth__box">
        <div className="mz-row" style={{ justifyContent: "space-between" }}>
          <div>
            <BrandLogo label={t("name")} className="mz-logo--auth" />
            <p className="mz-meta">{t("tagline")}</p>
          </div>
          <LocaleToggle />
        </div>
        {children}
      </div>
    </main>
  );
}
