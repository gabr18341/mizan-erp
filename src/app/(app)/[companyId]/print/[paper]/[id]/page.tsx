import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import type { ReactNode } from "react";
import { z } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { NoPrint, Row, Stack } from "@/components/ui/layout";
import { hrService } from "@/features/hr/service";
import { platformService } from "@/features/platform/service";
import { purchasesService } from "@/features/purchases/service";
import { SharedDocumentView } from "@/features/sales/components/SharedDocumentView";
import { salesService } from "@/features/sales/service";
import { currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { canReadReceipts, canReadReturns } from "@/lib/nav/sections";
import { sellerSnapshot } from "@/lib/print/company";
import { isInAppPaper } from "@/lib/print/in-app";
import type { InAppPaper } from "@/lib/print/in-app";
import type { ShellData, ShellPermissions } from "@/types/platform";
import type { PrintSource, SharedDocument } from "@/types/share";
import { hrShell } from "../../../hr/hr-ctx";
import { purchaseShell } from "../../../purchases/purchases-ctx";
import { getShell } from "../../../shell-data";

/**
 * A document printed inside the app (owner, 2026-12-23: every document printed from inside carries the company's logo): the paper of its
 * share link (SharedDocumentView) with the logo, for the signed-in member. The figures are read from the document's own rows under his
 * session: no public link is made or used, and nothing is changed by printing.
 */
export default function PrintPage({ params, searchParams }: PageProps<"/[companyId]/print/[paper]/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Paper params={params} searchParams={searchParams} />
    </Suspense>
  );
}

type Gate = { shell: ShellData; refusal: null } | { shell: ShellData | null; refusal: ReactNode };
type Read = { src: PrintSource | null; back: string };

async function salesShell(companyId: string, allowed: (c: ShellPermissions) => boolean): Promise<Gate> {
  const shell = await getShell(companyId);
  return shell && allowed(shell.can) ? { shell, refusal: null } : { shell, refusal: <NoPermission /> };
}

/** For each paper: the gate of the document's own page (RLS decides again, row by row), its reader, and the way back to it. */
const PAPERS: Record<InAppPaper, { gate: (companyId: string) => Promise<Gate>; read: (companyId: string, id: string, shell: ShellData) => Promise<Read> }> = {
  sales_invoice: {
    gate: (c) => salesShell(c, (can) => can.salesCreate || can.salesPost || can.customersView),
    read: async (c, id, shell) => ({ src: await salesService.invoicePaper(c, id, shell.allBranches), back: `sales/invoices/${id}` }),
  },
  sales_quote: {
    gate: (c) => salesShell(c, (can) => can.salesCreate || can.salesPost),
    read: async (c, id) => ({ src: await salesService.quotePaper(c, id), back: `sales/quotes/${id}` }),
  },
  sales_return: { gate: (c) => salesShell(c, canReadReturns), read: async (c, id) => ({ src: await salesService.returnPaper(c, id), back: `sales/returns/${id}` }) },
  customer_receipt: { gate: (c) => salesShell(c, canReadReceipts), read: async (c, id) => ({ src: await salesService.receiptPaper(c, id), back: `sales/receipts/${id}` }) },
  purchase_order: {
    gate: (c) => purchaseShell(c, (can) => !!(can.purchaseOrder || can.purchaseInvoice)),
    read: async (c, id) => ({ src: await purchasesService.orderPaper(c, id), back: `purchases/orders/${id}` }),
  },
  payslip: {
    gate: (c) => hrShell(c, (can) => !!can.hrPayrollView, "payroll"),
    read: async (c, id) => { const src = await hrService.payslipPaper(c, id); return { src, back: `hr/payroll/${src?.runId ?? ""}` }; },
  },
};

async function Paper({ params, searchParams }: { params: Promise<{ companyId: string; paper: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId, paper, id }, sp] = await Promise.all([params, searchParams]);
  if (!isInAppPaper(paper)) notFound();
  const { shell, refusal } = await PAPERS[paper].gate(companyId);
  if (refusal || !shell) return refusal;
  if (!z.uuid().safeParse(id).success) notFound();
  const { src, back } = await PAPERS[paper].read(companyId, id, shell);
  if (!src) notFound();
  const [t, { company, logo }] = await Promise.all([getTranslations("printDoc"), platformService.printLetterhead(companyId)]);
  // the seller as the document was issued, else (a draft quote or order) as he is now: the share link's rule
  const doc = { ...src.doc, company: sellerSnapshot(src.seller) ?? company } as SharedDocument;
  return (
    <Stack gap="lg">
      <NoPrint>
        <Stack>
          <Row><Button variant="ghost" href={hrefWithBranch(`/${companyId}/${back}`, currentBranchId(sp, shell.branches))}>{t("backToDocument")}</Button></Row>
          {src.partial ? <Alert tone="warning">{t("partial")}</Alert> : null}
        </Stack>
      </NoPrint>
      <SharedDocumentView doc={doc} both={sp.lang === "both"} logo={logo} />
    </Stack>
  );
}
