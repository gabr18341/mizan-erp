"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { setLocaleAction } from "@/features/locale/actions";
import { Icon } from "./ui/Icon";

/**
 * Arabic is the default; this flips to English and back. The label is written in the target language. `inMenu`: the side menu's
 * foot, with a globe before the label (the folded menu shows the globe alone and the label beside it on hover and focus).
 */
export function LocaleToggle({ inMenu = false }: { inMenu?: boolean }) {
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
      {inMenu ? <><Icon name="globe" /><span className="mz-sidebar__foot-text">{t("switchTo")}</span></> : t("switchTo")}
    </button>
  );
}
