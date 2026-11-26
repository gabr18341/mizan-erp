"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { setLocaleAction } from "@/features/locale/actions";

/** Arabic is the default; this flips to English and back. The label is written in the target language. */
export function LocaleToggle() {
  const t = useTranslations("locale");
  const locale = useLocale();
  const router = useRouter();
  const target = locale === "ar" ? "en" : "ar";
  return (
    <button
      type="button"
      className="mz-btn mz-btn--ghost"
      lang={target}
      onClick={async () => {
        await setLocaleAction(target);
        router.refresh();
      }}
    >
      {t("switchTo")}
    </button>
  );
}
