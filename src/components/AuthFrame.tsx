import { useTranslations } from "next-intl";
import type { ReactNode } from "react";
import { BrandLogo } from "./brand/BrandLogo";
import { LocaleToggle } from "./LocaleToggle";
import { Icon } from "./ui/Icon";

/**
 * The frame of login, signup, invite and onboarding. Phone: one calm column (logo, language, the form). From 960px a split
 * screen in the manner of Stripe, Linear and Qoyod: the form on the start side, on paper; the brand on the end side, in nile,
 * with the thin scale of the landing page, what Mizan does in three lines (each marked with a small scale), and a balanced trial balance as the picture.
 */
export function AuthFrame({ children }: { children: ReactNode }) {
  const t = useTranslations("brand");
  const f = useTranslations("auth.frame");
  return (
    <main className="mz-auth">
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
        <svg className="mz-auth__scale" viewBox="0 0 120 120" aria-hidden="true" focusable="false">
          <path className="mz-auth__scale-line" d="M60 22v74M24 96h72" />
          <circle className="mz-auth__scale-dot" cx="60" cy="22" r="5" />
          <g className="mz-auth__scale-beam">
            <path className="mz-auth__scale-line" d="M22 40h76" />
            <path className="mz-auth__scale-line" d="M22 40l-12 30h24zM98 40l-12 30h24z" />
          </g>
        </svg>
        <div className="mz-auth__copy">
          <p className="mz-auth__kicker">{t("tagline")}</p>
          <h2 className="mz-auth__heading">{f("heading")}</h2>
          <p className="mz-auth__lead">{f("lead")}</p>
          <ul className="mz-auth__points">
            {(["point1", "point2", "point3"] as const).map((k) => (
              <li key={k}>
                <span className="mz-auth__tick">
                  <Icon name="scale" size="sm" />
                </span>
                {f(k)}
              </li>
            ))}
          </ul>
        </div>
        {/* the picture: debit equals credit, the promise of the name */}
        <figure className="mz-auth__ledger" aria-hidden="true">
          <figcaption className="mz-auth__ledger-head">
            <span>{f("cardTitle")}</span>
            <span className="mz-auth__ledger-ok">
              <Icon name="check" size="sm" />
              {f("balanced")}
            </span>
          </figcaption>
          <div className="mz-auth__ledger-row">
            <span>{f("debit")}</span>
            <bdi dir="ltr">1,250,000.00</bdi>
          </div>
          <div className="mz-auth__ledger-row">
            <span>{f("credit")}</span>
            <bdi dir="ltr">1,250,000.00</bdi>
          </div>
        </figure>
      </aside>
    </main>
  );
}
