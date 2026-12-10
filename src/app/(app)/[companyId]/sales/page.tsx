import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { NavCard, NavCardGrid } from "@/components/ui/NavCard";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { InvoiceList } from "@/features/sales/components/InvoiceList";
import { salesService } from "@/features/sales/service";
import { posReviewService } from "@/features/pos-review/service";
import { getShell } from "../shell-data";
import { salesSections } from "@/lib/nav/sections";
import { RouteSkeleton } from "@/components/Loaders";

export default function SalesPage({ params }: PageProps<"/[companyId]/sales">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="hub" />}>
      <Sales params={params} />
    </Suspense>
  );
}

async function Sales({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const [t, tAll, shell] = await Promise.all([getTranslations("sales"), getTranslations(), getShell(companyId)]);
  const can = shell?.can;
  if (!can || salesSections(companyId, can).length === 0) return <NoPermission />;
  const [recent, issues] = await Promise.all([
    can.salesCreate || can.salesPost ? salesService.invoices(companyId, { limit: 20 }) : [],
    // the POS review card shows how many issues wait (fix wave 6; RLS: the member's branches)
    can.posSyncResolve ? posReviewService.counts(companyId, null) : null,
  ]);
  const waiting = issues ? issues.rejected + issues.review : 0;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
      <NavCardGrid label={t("title")}>
        {salesSections(companyId, can).map((s) => (
          <NavCard key={s.key} href={s.href} icon={s.icon} title={tAll(s.label)} description={tAll(s.desc)}
            badge={s.key === "posReview" && waiting > 0 ? String(waiting) : undefined} />
        ))}
      </NavCardGrid>
      {can.salesCreate || can.salesPost ? <InvoiceList companyId={companyId} rows={recent} /> : null}
    </Stack>
  );
}
