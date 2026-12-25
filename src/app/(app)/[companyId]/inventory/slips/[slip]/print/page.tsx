import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { SlipPrintView } from "@/features/inventory/components/slips/views-slip";
import { readSlipPage } from "../read-slip";

/** The slip as the sheet it prints (opened by «اطبع» of a document's slips), with the company's logo. */
export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/slips/[slip]/print">) {
  return <Suspense fallback={<RouteSkeleton variant="detail" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

async function Body({ params, searchParams }: { params: Promise<{ companyId: string; slip: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, slip }, sp] = await Promise.all([params, searchParams]);
  const read = await readSlipPage(companyId, slip, sp);
  return read.slip ? <SlipPrintView ctx={read.ctx} slip={read.slip} letterhead={read.letterhead} /> : read.refusal;
}
