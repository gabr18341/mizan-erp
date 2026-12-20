import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AuthLoader } from "@/components/Loaders";
import { Banner } from "@/components/ui/Banner";
import { Card } from "@/components/ui/Card";
import { ForgotPasswordForm } from "@/features/platform/components/ForgotPasswordForm";

export default function ForgotPasswordPage({ searchParams }: PageProps<"/forgot-password">) {
  return (
    <Suspense fallback={<AuthLoader />}>
      <ForgotPassword searchParams={searchParams} />
    </Suspense>
  );
}

// ?expired=1: /reset-password sent a signed-in visitor here because the recovery link's window had passed (or the link was used).
async function ForgotPassword({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const expired = (await searchParams).expired === "1";
  const t = await getTranslations("auth.forgot");
  return (
    <Card>
      <div className="mz-stack">
        <h1 className="mz-h-page">{t("title")}</h1>
        {expired ? <Banner tone="warn">{t("expired")}</Banner> : null}
        <ForgotPasswordForm />
      </div>
    </Card>
  );
}
