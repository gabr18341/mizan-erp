import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AuthLoader } from "@/components/Loaders";
import { Card } from "@/components/ui/Card";
import { CheckEmailPanel } from "@/features/platform/components/CheckEmailPanel";

// The pending address lives in sessionStorage (see lib/auth/pending.ts), not in the URL.
export default function CheckEmailPage() {
  return (
    <Suspense fallback={<AuthLoader />}>
      <CheckEmail />
    </Suspense>
  );
}

async function CheckEmail() {
  const t = await getTranslations("auth.checkEmail");
  return (
    <Card>
      <div className="mz-stack">
        <h1 className="mz-h-page">{t("title")}</h1>
        <CheckEmailPanel />
      </div>
    </Card>
  );
}
