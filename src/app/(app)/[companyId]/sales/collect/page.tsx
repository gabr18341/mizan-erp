import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { CollectForm } from "@/features/sales/components/CollectForm";
import { money } from "@/features/sales/components/format";
import { salesService } from "@/features/sales/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";

export default function CollectPage({ params, searchParams }: PageProps<"/[companyId]/sales/collect">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Collect params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Collect({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, shell] = await Promise.all([getTranslations("sales.collect"), getShell(companyId)]);
  if (!shell?.can.receiptPost) return <NoPermission />;
  const [aging, boxes] = await Promise.all([salesService.arAging(companyId), salesService.cashBoxes(companyId)]);
  const debtors = (aging?.rows ?? []).filter((r) => r.balance > 0).map((r) => ({
    id: r.customer_id, currency: r.currency, label: `${r.name} — ${t("owes", { amount: money(String(r.balance), r.currency) })}`,
  }));
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} />
      <CollectForm companyId={companyId} debtors={debtors} boxes={boxes} initialCustomer={typeof sp.customer === "string" ? sp.customer : undefined}
        back={safeReturnPath(sp[RETURN_PARAM], companyId)} />
    </Stack>
  );
}
