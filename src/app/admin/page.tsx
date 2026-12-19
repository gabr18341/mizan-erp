import { getTranslations } from "next-intl/server";
import Link from "next/link";
import { redirect } from "next/navigation";
import { Suspense } from "react";
import { AuthFrame } from "@/components/AuthFrame";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { AdminCredits, AdminMethods, AdminPlans, AdminPlatformSettings, AdminRequests } from "@/features/billing/components/AdminBilling";
import { billingService } from "@/features/billing/service";
import { AdminCompanies } from "@/features/platform/components/AdminCompanies";
import { AdminSignOut } from "@/features/platform/components/AdminSignOut";
import { platformService } from "@/features/platform/service";
import { twoStepHref } from "@/lib/actions/two-step";

export default function AdminPage() {
  return (
    <Suspense fallback={null}>
      <Admin />
    </Suspense>
  );
}

// The RPC answers INSUFFICIENT_PERMISSION unless the caller is in platform_admins, MFA_REQUIRED below aal2; nothing else is read first.
// T005 Task 10b: the subscription requests queue (pending first, with the in-app pending count), plans and prices, payment methods and
// the platform WhatsApp number, above the companies list. T005 Task 10c: the company credits.
async function Admin() {
  const res = await platformService.adminCompanies();
  // T005 Task 13b: a platform admin without the second step in this session (MFA_REQUIRED, only ever said to an admin): the code, or
  // the setup of an authenticator when he has none, then back here
  if (!res.ok && res.code === "MFA_REQUIRED") redirect(twoStepHref("/admin"));
  if (!res.ok) {
    return (
      <AuthFrame>
        <NoPermission />
      </AuthFrame>
    );
  }
  const [t, plans, billing, requests, mine] = await Promise.all([
    getTranslations("admin"), platformService.listPlans(), billingService.adminOverview(), billingService.adminRequests({ limit: 50 }),
    platformService.myCompanies(),
  ]);
  return (
    <main className="mz-main" style={{ marginInline: "auto" }}>
      <div className="mz-stack mz-stack--lg">
        <div className="mz-row" style={{ justifyContent: "space-between", alignItems: "flex-start" }}>
          <div>
            <Eyebrow>{t("eyebrow")}</Eyebrow>
            <h1 className="mz-h-page">{t("title")}</h1>
          </div>
          <AdminSignOut />
        </div>
        {/* T005 Task 14: "/" lands a platform admin here; the companies he is a member of (RLS: his own only) stay one tap away */}
        {mine.length > 0 ? (
          <nav aria-label={t("myCompanies")} className="mz-row">
            <span className="mz-meta">{t("myCompanies")}</span>
            {mine.map((c) => (
              <Link key={c.id} className="mz-link mz-link--tap" href={`/${c.id}`}>
                {c.name}
              </Link>
            ))}
          </nav>
        ) : null}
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
