import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { CountedAfterSale } from "@/features/sales/components/CountedAfterSale";
import { InvoiceView } from "@/features/sales/components/InvoiceView";
import type { InvoiceDetail } from "@/types/sales";
import { INVOICE, sampleInvoice } from "../deliveries-sample";
import { sampleShell } from "../sample";

/** The goods left with it; paid at the sale and nothing collected since. */
const office: InvoiceDetail = { ...sampleInvoice, deliveryMode: "immediate", delivery: null, lines: sampleInvoice.lines.map((l) => ({ ...l, delivery: undefined })) };
const STATES: Record<string, { inv: InvoiceDetail; returned?: string; counted?: true; canCancelReceipt?: false }> = {
  office: { inv: office },
  counted: { inv: office, counted: true },
  delivered: { inv: sampleInvoice },
  settled: { inv: { ...office, allocated: "100000", openAmount: "264500.00" }, canCancelReceipt: false },
  returned: { inv: office, returned: "29000" },
  till: { inv: { ...office, origin: "pos", number: "MAIN1-000212" } },
  cancelled: { inv: { ...office, status: "cancelled", openAmount: "0", allocated: "0", cancelled: { reason: "سُجّلت مرتين", by: { email: null, role: "owner" }, at: "2026-12-27 14:05", reversalId: INVOICE } } },
};

/** A posted sales invoice with «ألغِ الفاتورة» (the real page: sales/invoices/[id]). ?state= one of STATES. */
export default function InvoiceCancelPreview({ searchParams }: PageProps<"/design/invoice-cancel">) {
  return <Suspense fallback={null}><DesignGate><Body searchParams={searchParams} /></DesignGate></Suspense>;
}

async function Body({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const s = STATES[String((await searchParams).state)] ?? STATES.office;
  const companyId = sampleShell.company.id;
  const warning = s.counted ? <CountedAfterSale counts={[{ id: INVOICE, number: "CNT-MAIN-000009" }]} hrefOf={(id) => `/${companyId}/inventory/counts/${id}`} /> : undefined;
  return (
    <AppShell logos={shellLogos} data={sampleShell}>
      <InvoiceView companyId={companyId} branch={null} inv={s.inv} canReturn canDeliver journalHref={(id) => `/${companyId}/accounting/journals/${id}`}
        cancel={s.inv.status === "posted" ? { returned: s.returned ?? "0", canCancelReceipt: s.canCancelReceipt ?? true, warning } : undefined} />
    </AppShell>
  );
}
