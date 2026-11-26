import { useTranslations } from "next-intl";
import type { ReactNode } from "react";
import { LocaleToggle } from "./LocaleToggle";

/** Centered column for login, signup, invite and onboarding. The wordmark stays text until the logo SVGs arrive. */
export function AuthFrame({ children }: { children: ReactNode }) {
  const t = useTranslations("brand");
  return (
    <main className="mz-auth">
      <div className="mz-auth__box">
        <div className="mz-row" style={{ justifyContent: "space-between" }}>
          <div>
            <span className="mz-brand">{t("name")}</span>
            <p className="mz-meta">{t("tagline")}</p>
          </div>
          <LocaleToggle />
        </div>
        {children}
      </div>
    </main>
  );
}
