import { getTranslations } from "next-intl/server";
import { redirect } from "next/navigation";
import { Suspense } from "react";
import { Card } from "@/components/ui/Card";
import { ResetPasswordForm } from "@/features/platform/components/ResetPasswordForm";
import { platformService } from "@/features/platform/service";

export default function ResetPasswordPage() {
  return (
    <Suspense fallback={null}>
      <ResetPassword />
    </Suspense>
  );
}

// Public in the proxy on purpose: without a recovery session (expired or never opened link) the visitor goes to
// /forgot-password, not to /login. The recovery session is created by /auth/confirm (verifyOtp sets the cookies).
async function ResetPassword() {
  if (!(await platformService.currentUserId())) redirect("/forgot-password");
  const t = await getTranslations("auth.reset");
  return (
    <Card>
      <div className="mz-stack">
        <h1 className="mz-h-page">{t("title")}</h1>
        <ResetPasswordForm />
      </div>
    </Card>
  );
}
