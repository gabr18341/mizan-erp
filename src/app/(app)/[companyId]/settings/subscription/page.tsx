import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { ReturnBanner } from "@/components/ReturnBanner";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { PageState } from "@/components/ui/Alert";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { SubscriptionPanel } from "@/features/billing/components/SubscriptionPanel";
import { billingService } from "@/features/billing/service";
import { todayIso } from "@/lib/date/dates";
import { getShell } from "../../shell-data";

/**
 * «الاشتراك» (T005 Task 10b, owner decision 3): the owner (settings.manage) sees the plan, its limits and usage, pays by transfer and sends the
 * transaction details with the receipt image. subscription_overview authorizes it (also on a read-only company). Opened from a plan limit
 * or a read-only refusal (fix link `subscription`), it offers the way back.
 */
export default function SubscriptionPage({ params, searchParams }: PageProps<"/[companyId]/settings/subscription">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Body params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.settings) return <NoPermission />;
  const [t, ts, res] = await Promise.all([getTranslations("billing"), getTranslations("settings"), billingService.overview(companyId)]);
  const te = await getTranslations("errors");
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={ts("eyebrow")} title={t("title")} intro={t("intro")} />
      <ReturnBanner companyId={companyId} searchParams={searchParams} />
      {res.ok ? (
        <SubscriptionPanel companyId={companyId} data={res.data} today={todayIso("Africa/Khartoum")} />
      ) : (
        <PageState tone="error">{te(res.code)}</PageState>
      )}
    </Stack>
  );
}
