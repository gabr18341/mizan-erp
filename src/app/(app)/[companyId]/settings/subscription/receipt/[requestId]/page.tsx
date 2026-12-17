import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert } from "@/components/ui/Alert";
import { SubscriptionReceipt } from "@/features/billing/components/SubscriptionReceipt";
import { billingService } from "@/features/billing/service";
import { getShell } from "../../../../shell-data";

/** The owner's subscription receipt of an approved request (from subscription_overview: settings.manage). */
export default function SubscriptionReceiptPage({ params }: PageProps<"/[companyId]/settings/subscription/receipt/[requestId]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Body params={params} />
    </Suspense>
  );
}

async function Body({ params }: { params: Promise<{ companyId: string; requestId: string }> }) {
  const { companyId, requestId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.settings) return <NoPermission />;
  const [t, res] = await Promise.all([getTranslations("billing"), billingService.overview(companyId)]);
  const request = res.ok ? res.data.requests.find((r) => r.id === requestId && r.status === "approved") : undefined;
  if (!res.ok || !request) return <Alert tone="warning">{t("doc.notFound")}</Alert>;
  const planName = res.data.plans.find((p) => p.code === request.planCode)?.name ?? request.planCode;
  return <SubscriptionReceipt request={request} companyName={res.data.company.name} planName={planName} back={`/${companyId}/settings/subscription`} />;
}
