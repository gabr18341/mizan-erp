import { Suspense } from "react";
import { VoucherNewPage } from "../../voucher-pages";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/receipt-vouchers/new">) {
  return <Suspense fallback={null}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  return <VoucherNewPage companyId={companyId} sp={sp} direction="receipt" />;
}
