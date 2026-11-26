import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AuthFrame } from "@/components/AuthFrame";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { AdminCompanies } from "@/features/platform/components/AdminCompanies";
import { platformService } from "@/features/platform/service";

export default function AdminPage() {
  return (
    <Suspense fallback={null}>
      <Admin />
    </Suspense>
  );
}

// The RPC answers INSUFFICIENT_PERMISSION unless the caller is in platform_admins; nothing else is read first.
async function Admin() {
  const res = await platformService.adminCompanies();
  if (!res.ok) {
    return (
      <AuthFrame>
        <NoPermission />
      </AuthFrame>
    );
  }
  const [t, plans] = await Promise.all([getTranslations("admin"), platformService.listPlans()]);
  return (
    <main className="mz-main" style={{ marginInline: "auto" }}>
      <div className="mz-stack mz-stack--lg">
        <div>
          <Eyebrow>{t("eyebrow")}</Eyebrow>
          <h1 className="mz-h-page">{t("title")}</h1>
        </div>
        <AdminCompanies companies={res.data} plans={plans} />
      </div>
    </main>
  );
}
