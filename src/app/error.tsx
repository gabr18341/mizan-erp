"use client";

import { useTranslations } from "next-intl";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";

export default function ErrorPage({ reset }: { error: Error; reset: () => void }) {
  const t = useTranslations("error");
  return (
    <main className="mz-auth">
      <div className="mz-auth__box">
        <Banner tone="error" action={<Button onClick={reset}>{t("retry")}</Button>}>
          {t("title")}
        </Banner>
      </div>
    </main>
  );
}
