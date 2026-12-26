import { useTranslations } from "next-intl";
import type { ReactNode } from "react";
import { BrandLogo } from "./brand/BrandLogo";
import { ForgetNotes } from "./ForgetNotes";
import { LocaleToggle } from "./LocaleToggle";
import { Icon } from "./ui/Icon";

/**
 * The frame of login, signup, invite and onboarding. Phone and tablet: one calm column (logo, language, the form). From 960px a
 * split screen: the form on the start side, on paper; the brand on the end side, in nile, where the illustration (a copper
 * balance weighing the ledgers against the stock, src/assets/auth) is the picture and the headline and three plain sentences sit in
 * the empty dark space above it. The illustration is a CSS background (app.css, .mz-auth__brand): no client JS, no layout shift,
 * and the hidden panel on a phone never downloads it.
 */
export function AuthFrame({ children }: { children: ReactNode }) {
  const t = useTranslations("brand");
  const f = useTranslations("auth.frame");
  return (
    <main className="mz-auth">
      <ForgetNotes />
      <section className="mz-auth__panel">
        <header className="mz-auth__top">
          <BrandLogo label={t("name")} className="mz-auth__logo" />
          <LocaleToggle />
        </header>
        <div className="mz-auth__box">{children}</div>
        <p className="mz-auth__secure">
          <Icon name="shield" size="sm" />
          {f("secure")}
        </p>
      </section>
      <aside className="mz-auth__brand" aria-label={f("kicker")}>
        <div className="mz-auth__copy">
          <h2 className="mz-auth__heading">{f("heading")}</h2>
          <p className="mz-auth__lead">{f("lead")}</p>
          <ul className="mz-auth__points">
            {(["point1", "point2", "point3"] as const).map((k) => (
              <li key={k}>{f(k)}</li>
            ))}
          </ul>
        </div>
      </aside>
    </main>
  );
}
