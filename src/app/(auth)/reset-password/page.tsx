import { getTranslations } from "next-intl/server";
import { cookies } from "next/headers";
import { redirect } from "next/navigation";
import { Suspense } from "react";
import { AuthLoader } from "@/components/Loaders";
import { Card } from "@/components/ui/Card";
import { ResetPasswordForm } from "@/features/platform/components/ResetPasswordForm";
import { platformService } from "@/features/platform/service";
import { RECOVERY_COOKIE } from "@/lib/actions/auth-recovery";

export default function ResetPasswordPage() {
  return (
    <Suspense fallback={<AuthLoader />}>
      <ResetPassword />
    </Suspense>
  );
}

// Public in the proxy on purpose; the decision is here. Only a fresh session made by verifying a recovery link may set a
// new password: otp/recovery `amr` under 15 minutes (server-validated getClaims) AND the httpOnly `mz_recovery` cookie that
// /auth/confirm sets after a recovery verify, equal to the session's `session_id`. Anything else goes to /forgot-password.
// A UX gate: the security is that only the mailbox owner gets a fresh otp session, plus Supabase's "Secure password change"
// for older sessions (see lib/actions/auth-recovery.ts).
async function ResetPassword() {
  const cookie = (await cookies()).get(RECOVERY_COOKIE)?.value;
  if (!(await platformService.hasRecoverySession(cookie))) redirect("/forgot-password");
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
