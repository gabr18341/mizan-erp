import { Suspense } from "react";
import { VoucherNewPage } from "../../voucher-page-new";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/receipt-vouchers/new">) {
  return <Suspense fallback={<RouteSkeleton variant="form" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  return <VoucherNewPage companyId={companyId} sp={sp} direction="receipt" />;
}
