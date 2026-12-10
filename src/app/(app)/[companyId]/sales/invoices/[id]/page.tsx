import { notFound } from "next/navigation";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { InvoiceView } from "@/features/sales/components/InvoiceView";
import { salesService } from "@/features/sales/service";
import { posReviewService } from "@/features/pos-review/service";
import { getShell } from "../../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function InvoicePage({ params, searchParams }: PageProps<"/[companyId]/sales/invoices/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Invoice params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Invoice({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, id }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.salesCreate && !shell?.can.salesPost && !shell?.can.customersView) return <NoPermission />;
  const inv = await salesService.invoice(companyId, id);
  if (!inv) notFound();
  const warnings = typeof sp.warn === "string" ? sp.warn.split(".").filter((c) => /^[A-Z_]{3,40}$/.test(c)).slice(0, 10) : [];
  // a till sale waiting for a manager: a link to its open review (fix wave 6; read only by holders of pos.sync.resolve)
  const reviewId = inv.origin === "pos" && shell.can.posSyncResolve ? await posReviewService.openReviewOf(companyId, inv.id) : null;
  return <InvoiceView companyId={companyId} inv={inv} saved={sp.saved === "1"} warnings={warnings} canReturn={shell.can.returnPost}
    reviewHref={reviewId ? `/${companyId}/sales/pos-review/${reviewId}` : undefined} />;
}
