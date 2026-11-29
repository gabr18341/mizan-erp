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

// Public in the proxy on purpose; the decision is here. Only a session made by verifying a recovery link (the `amr`
// claim, read through the server-validated getClaims, under 15 minutes old) may set a new password. An ordinary
// signed-in session, an expired link or no session goes to /forgot-password. Supabase's "Secure password change"
// is the control that also stops a direct updateUser call; this page is the UX gate.
async function ResetPassword() {
  if (!(await platformService.hasRecoverySession())) redirect("/forgot-password");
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
