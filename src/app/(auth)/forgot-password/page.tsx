import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AuthLoader } from "@/components/Loaders";
import { Card } from "@/components/ui/Card";
import { ForgotPasswordForm } from "@/features/platform/components/ForgotPasswordForm";

export default function ForgotPasswordPage() {
  return (
    <Suspense fallback={<AuthLoader />}>
      <ForgotPassword />
    </Suspense>
  );
}

async function ForgotPassword() {
  const t = await getTranslations("auth.forgot");
  return (
    <Card>
      <div className="mz-stack">
        <h1 className="mz-h-page">{t("title")}</h1>
        <ForgotPasswordForm />
      </div>
    </Card>
  );
}
