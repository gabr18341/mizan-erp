import { getTranslations } from "next-intl/server";
import { redirect } from "next/navigation";
import { Suspense } from "react";
import { AuthFrame } from "@/components/AuthFrame";
import { NoPermission } from "@/components/NoPermission";
import { Alert } from "@/components/ui/Alert";
import { Stack } from "@/components/ui/layout";
import { SubscriptionReceipt } from "@/features/billing/components/SubscriptionReceipt";
import { billingService } from "@/features/billing/service";
import { twoStepHref } from "@/lib/actions/two-step";

/** The subscription receipt of an approved request, for the platform team (admin_subscription_requests: platform admins only). */
export default function AdminReceiptPage({ params }: PageProps<"/admin/receipts/[requestId]">) {
  return (
    <Suspense fallback={null}>
      <Body params={params} />
    </Suspense>
  );
}

async function Body({ params }: { params: Promise<{ requestId: string }> }) {
  const { requestId } = await params;
  if (!/^[0-9a-f-]{36}$/.test(requestId)) return <AuthFrame><NoPermission /></AuthFrame>;
  const res = await billingService.adminRequests({ requestId, limit: 1 });
  if (!res.ok && res.code === "MFA_REQUIRED") redirect(twoStepHref(`/admin/receipts/${requestId}`)); // T005 Task 13b
  if (!res.ok) return <AuthFrame><NoPermission /></AuthFrame>;
  const t = await getTranslations("billing");
  const r = res.data.items.find((x) => x.id === requestId && x.status === "approved");
  return (
    <Stack gap="lg">
      {r ? <SubscriptionReceipt request={r} companyName={r.companyName} planName={r.planName} back="/admin?tab=requests&status=approved" /> : <Alert tone="warning">{t("doc.notFound")}</Alert>}
    </Stack>
  );
}
