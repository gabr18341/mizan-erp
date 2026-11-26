import { useTranslations } from "next-intl";

/** Placeholder while the company shell streams in (no data, no layout shift for the top bar). */
export function ShellSkeleton() {
  const t = useTranslations("common");
  return (
    <div className="mz-shell" aria-busy="true">
      <div className="mz-top" />
      <main className="mz-main">
        <p role="status" className="mz-meta">
          {t("loading")}
        </p>
      </main>
    </div>
  );
}
