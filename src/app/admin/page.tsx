import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AuthFrame } from "@/components/AuthFrame";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { AdminCredits, AdminMethods, AdminPlans, AdminPlatformSettings, AdminRequests } from "@/features/billing/components/AdminBilling";
import { billingService } from "@/features/billing/service";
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
// T005 Task 10b: the subscription requests queue (pending first, with the in-app pending count), plans and prices, payment methods and
// the platform WhatsApp number, above the companies list. T005 Task 10c: the company credits.
async function Admin() {
  const res = await platformService.adminCompanies();
  if (!res.ok) {
    return (
      <AuthFrame>
        <NoPermission />
      </AuthFrame>
    );
  }
  const [t, plans, billing, requests] = await Promise.all([
    getTranslations("admin"), platformService.listPlans(), billingService.adminOverview(), billingService.adminRequests({ limit: 50 }),
  ]);
  return (
    <main className="mz-main" style={{ marginInline: "auto" }}>
      <div className="mz-stack mz-stack--lg">
        <div>
          <Eyebrow>{t("eyebrow")}</Eyebrow>
          <h1 className="mz-h-page">{t("title")}</h1>
        </div>
        {requests.ok ? <AdminRequests items={requests.data.items} pendingCount={requests.data.pendingCount} /> : null}
        <AdminCompanies companies={res.data} plans={plans} credits={billing.ok ? billing.data.credits : []} />
        {billing.ok ? (
          <>
            <AdminCredits credits={billing.data.credits} truncated={billing.data.creditsTruncated} />
            <AdminPlans plans={billing.data.plans} />
            <AdminMethods methods={billing.data.methods} />
            <AdminPlatformSettings whatsappNumber={billing.data.whatsappNumber} />
          </>
        ) : null}
      </div>
    </main>
  );
}
