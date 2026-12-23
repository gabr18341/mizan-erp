import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import type { ReactNode } from "react";
import { z } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Button } from "@/components/ui/Button";
import { NoPrint, Row, Stack } from "@/components/ui/layout";
import { platformService } from "@/features/platform/service";
import { SharedDocumentView } from "@/features/sales/components/SharedDocumentView";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { canReadReceipts, canReadReturns } from "@/lib/nav/sections";
import { isInAppPaper } from "@/lib/print/in-app";
import type { InAppPaper } from "@/lib/print/in-app";
import type { ShellData, ShellPermissions } from "@/types/platform";
import { hrShell } from "../../../hr/hr-ctx";
import { purchaseShell } from "../../../purchases/purchases-ctx";
import { getShell } from "../../../shell-data";

/**
 * A document printed inside the app (owner, 2026-12-23: every document printed from inside carries the company's logo): the paper of its
 * share link (SharedDocumentView) with the logo, for the signed-in member. It reads two things: document_view (what the document's link
 * would show him, under his session) and the logo. No public link is made or used, and nothing is changed by printing.
 */
export default function PrintPage({ params, searchParams }: PageProps<"/[companyId]/print/[paper]/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <PaperOf params={params} searchParams={searchParams} />
    </Suspense>
  );
}

type Gate = { shell: ShellData; refusal: null } | { shell: ShellData | null; refusal: ReactNode };
type Paper = { gate: (companyId: string) => Promise<Gate>; /** the document's own page, where «back» goes */ page: (id: string, run: string | null) => string };

async function salesShell(companyId: string, allowed: (c: ShellPermissions) => boolean): Promise<Gate> {
  const shell = await getShell(companyId);
  return shell && allowed(shell.can) ? { shell, refusal: null } : { shell, refusal: <NoPermission /> };
}

/** For each paper: the gate of the document's own page (document_view decides again, by the document's branch), and the way back to it. */
const PAPERS: Record<InAppPaper, Paper> = {
  sales_invoice: { gate: (c) => salesShell(c, (can) => can.salesCreate || can.salesPost || can.customersView), page: (id) => `sales/invoices/${id}` },
  sales_quote: { gate: (c) => salesShell(c, (can) => can.salesCreate || can.salesPost), page: (id) => `sales/quotes/${id}` },
  sales_return: { gate: (c) => salesShell(c, canReadReturns), page: (id) => `sales/returns/${id}` },
  customer_receipt: { gate: (c) => salesShell(c, canReadReceipts), page: (id) => `sales/receipts/${id}` },
  purchase_order: { gate: (c) => purchaseShell(c, (can) => !!(can.purchaseOrder || can.purchaseInvoice)), page: (id) => `purchases/orders/${id}` },
  payslip: { gate: (c) => hrShell(c, (can) => !!can.hrPayrollView, "payroll"), page: (_line, run) => (run ? `hr/payroll/${run}` : "hr/payroll") },
};

const uuid = (v: unknown): string | null => z.uuid().safeParse(v).data ?? null;

async function PaperOf({ params, searchParams }: { params: Promise<{ companyId: string; paper: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, paper, id }, sp] = await Promise.all([params, searchParams]);
  if (!isInAppPaper(paper)) notFound();
  const { shell, refusal } = await PAPERS[paper].gate(companyId);
  if (refusal || !shell) return refusal;
  if (!uuid(id)) notFound();
  const [t, doc, logo] = await Promise.all([getTranslations("printDoc"), platformService.documentView(companyId, paper, id), platformService.printLogo(companyId)]);
  if (!doc) notFound();
  const back = `/${companyId}/${PAPERS[paper].page(id, uuid(sp.run))}`;
  return (
    <Stack gap="lg">
      <NoPrint><Row><Button variant="ghost" href={hrefWithBranch(back, currentBranchId(sp, shell.branches))}>{t("backToDocument")}</Button></Row></NoPrint>
      <SharedDocumentView doc={doc} both={sp.lang === "both"} logo={logo} />
    </Stack>
  );
}
