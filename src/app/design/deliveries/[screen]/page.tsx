import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import type { ReactNode } from "react";
import { AppShell } from "@/components/AppShell";
import { DesignGate } from "@/components/DesignGate";
import { shellLogos } from "@/components/ShellLogos";
import { letterheadFrom } from "@/components/print-letterhead";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { ItemStockCard } from "@/features/inventory/components/ItemStockCard";
import { DeliveryForm } from "@/features/inventory/components/deliveries/DeliveryForm";
import { DeliveryNoteView, NotePapersView, UndeliveredView } from "@/features/inventory/components/deliveries/views-deliveries";
import { DocumentSlips } from "@/features/inventory/components/slips/DocumentSlips";
import type { SlipCtx } from "@/features/inventory/components/slips/slip-words";
import { readDeliveryLoad, readUndelivered } from "@/features/inventory/delivery-read";
import { readSlips } from "@/features/inventory/slip-read";
import { InvoiceList } from "@/features/sales/components/InvoiceList";
import { InvoiceView } from "@/features/sales/components/InvoiceView";
import { QuoteForm } from "@/features/sales/components/QuoteForm";
import { ReturnForm } from "@/features/sales/components/ReturnForm";
import { SaleForm } from "@/features/sales/components/SaleForm";
import { ReturnView } from "@/features/sales/components/SalesDocuments";
import { SharedDocumentView } from "@/features/sales/components/SharedDocumentView";
import { fail } from "@/lib/actions/result";
import { currentBranchId } from "@/lib/branch/current-branch";
import { documentPlace } from "@/lib/branch/document-default";
import { branchScope } from "@/lib/branch/list-scope";
import { undeliveredQuery } from "@/lib/inventory/deliveries";
import type { ShellData } from "@/types/platform";
import type { SharedReturn } from "@/types/share";
import { sampleRate } from "../../accounting-sample";
import { INVOICE, NOTES, creditPaper, noteSlips, sampleCredit, sampleCustomers, sampleDraft, sampleInvoice, sampleInvoices, sampleItemStock, sampleLoad, sampleNote, sampleQuote, sampleUndelivered } from "../../deliveries-sample";
import { sampleBoxes } from "../../print/office-sample";
import { sampleCompany, sampleLogo, sampleShared } from "../../print-sample";
import { sampleShell } from "../../sample";
import { I, ownerCtx, sampleNames, sampleWarehouses, storeCtx } from "../../stock-sample";

/**
 * The deliveries on sample data (T012): sale, quote, invoice, invoices, form (?error=1: a refusal), note (?saved=1, ?reversed=1, ?reverse=1), papers, report, rest, return, credit, credit-paper,
 * item. ?as=store: the storekeeper, who opens no invoice and sees no price.
 */
export default function DeliveriesPreview({ params, searchParams }: PageProps<"/design/deliveries/[screen]">) {
  return <Suspense fallback={null}><DesignGate><Body params={params} searchParams={searchParams} /></DesignGate></Suspense>;
}

const NONE = Object.fromEntries(Object.keys(sampleShell.can).map((k) => [k, false])) as unknown as ShellData["can"];
const storeShell: ShellData = { ...sampleShell, role: "storekeeper", can: { ...NONE, inventory: true, stockTransfer: true, stockCount: true, stockVoucher: true, stockVoucherPost: true, deliveryPost: true } };

async function Body({ params, searchParams }: { params: Promise<{ screen: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ screen }, sp] = await Promise.all([params, searchParams]);
  const store = sp.as === "store";
  const shell = store ? storeShell : sampleShell;
  const ctx: SlipCtx = { companyId: ownerCtx.companyId, branch: currentBranchId(sp, shell.branches), branchNames: ownerCtx.branchNames, can: shell.can, allBranches: true, me: store ? storeCtx.me : ownerCtx.me, people: sampleNames.people };
  const { companyId, branch } = ctx;
  const main = sampleShell.branches[0].id;
  const [letterhead, t, ts] = await Promise.all([letterheadFrom(sampleCompany, sampleLogo), getTranslations("inventory.deliveries"), getTranslations("sales")]);
  const warehouses = sampleWarehouses.map((w) => ({ id: w.id, code: w.code, name: w.nameAr, branchId: w.branchId }));
  const page = (title: string, body: ReactNode, eyebrow = ts("eyebrow")) => <Stack gap="lg"><PageHeader eyebrow={eyebrow} title={title} />{body}</Stack>;
  const load = readDeliveryLoad(sampleLoad)!;
  const slips = (note?: string) => readSlips(noteSlips(note)).rows;
  const note = sp.reversed === "1" ? "reversed" as const : "second" as const;
  const SCREENS: Record<string, () => ReactNode | Promise<ReactNode>> = {
    sale: () => page(ts("sale.title"), <SaleForm companyId={companyId} warehouses={warehouses} customers={sampleCustomers} boxes={sampleBoxes} taxes={[]} priceLists={[]} usd={null} draft={sampleDraft} initialWarehouseId={warehouses[0].id}
      place={documentPlace(sampleShell.branches, branch, "ar")} canCancelDraft canManageCustomers canCollect />),
    quote: () => page(ts("quotes.form.titleEdit", { number: sampleQuote.number ?? "" }), <QuoteForm companyId={companyId} warehouses={warehouses} branches={sampleShell.branches.map((b) => ({ id: b.id, name: b.nameAr }))} initialBranchId={main} customers={sampleCustomers}
      taxes={[]} priceLists={[]} usdRate={null} today="2026-12-25" canOverridePrice quote={sampleQuote} />),
    invoice: async () => <Stack gap="lg">{await InvoiceView({ companyId, branch, inv: sampleInvoice, saved: sp.saved === "1", canReturn: true, canDeliver: true })}<DocumentSlips companyId={companyId} branch={branch} slips={slips()} /></Stack>,
    invoices: () => page(ts("invoices.title"), <InvoiceList companyId={companyId} rows={sampleInvoices} branch={branch} canSell />),
    form: () => page(t("form.title", { number: load.number ?? "" }), <DeliveryForm companyId={companyId} load={load} today="2026-12-25" preview={sp.error === "1" ? fail("VALIDATION_FAILED", { errors: [{ line: 1, field: "qty", code: "exceeds_remaining", sold: 20, delivered: 15, cancelled: 0, remaining: 5 }] }) : undefined} />, t("eyebrow")),
    note: () => DeliveryNoteView({ ctx, note: sampleNote(note), slip: slips(NOTES[note])[0], letterhead, saved: sp.saved === "1", warnings: sp.saved === "1" ? ["INVOICE_UNPAID"] : [], moreToDeliver: note === "second", reverseOpen: sp.reverse === "1" }),
    papers: () => NotePapersView({ ctx, slips: slips().filter((s) => !s.cancelled).reverse(), letterhead, invoiceId: INVOICE }),
    report: () => { const asked = undeliveredQuery(sp); return UndeliveredView({ ctx, scope: branchScope(shell, sp, "/design/deliveries/report", ["warehouse", "after"]), list: sp.empty === "1" ? { rows: [], lines: 0, invoices: 0, next: null } : readUndelivered(sampleUndelivered),
      filters: { ...asked, errors: {}, raw: {}, search: "" }, warehouses: sampleWarehouses, customers: store ? [] : sampleCustomers, csvHref: "/api/inventory/deliveries/export?company=preview", nextHref: null, firstHref: null }); },
    rest: () => page(ts("return.restTitle", { number: sampleInvoice.number ?? "" }), <ReturnForm companyId={companyId} inv={sampleInvoice} boxes={sampleBoxes} rest />),
    return: () => page(ts("return.title", { number: sampleInvoice.number ?? "" }), <ReturnForm companyId={companyId} inv={sampleInvoice} boxes={sampleBoxes} warehouses={warehouses.filter((w) => w.branchId === main)} />),
    credit: () => ReturnView({ companyId, branch, doc: sampleCredit, saved: true }),
    "credit-paper": () => <SharedDocumentView doc={creditPaper(sampleShared.return as SharedReturn)} logo={sampleLogo} />,
    item: () => page(sampleNames.items[I.sugar].nameAr, <ItemStockCard companyId={companyId} itemCode="SUG1" unitName="حبة" rows={sampleItemStock} scopeLabel={sampleShell.company.name} branchId={branch} />, t("eyebrow")),
  };
  const render = SCREENS[screen];
  if (!render) notFound();
  return <AppShell logos={shellLogos} data={shell} rate={sampleRate}>{await render()}</AppShell>;
}
