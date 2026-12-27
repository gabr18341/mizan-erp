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
import { ReceiptNoteView, ReceiptPapersView } from "@/features/inventory/components/receipts/views-receipts";
import { DocumentSlips } from "@/features/inventory/components/slips/DocumentSlips";
import type { SlipCtx } from "@/features/inventory/components/slips/slip-words";
import { readSlips } from "@/features/inventory/slip-read";
import { PurchaseInvoiceForm } from "@/features/purchases/components/PurchaseInvoiceForm";
import { PurchaseInvoiceView } from "@/features/purchases/components/PurchaseInvoiceView";
import { ReturnForm } from "@/features/purchases/components/ReturnForm";
import { currentBranchId } from "@/lib/branch/current-branch";
import { documentPlace } from "@/lib/branch/document-default";
import type { ShellData } from "@/types/platform";
import { sampleRate } from "../../accounting-sample";
import { sampleBoxes } from "../../print/office-sample";
import { sampleCompany, sampleLogo } from "../../print-sample";
import { PURCHASE, receiptSlips, samplePurchase, sampleReceipt, sampleReceiptSupplier } from "../../receipts-sample";
import { sampleShell } from "../../sample";
import { ownerCtx, sampleNames, sampleWarehouses, storeCtx } from "../../stock-sample";

const NONE = Object.fromEntries(Object.keys(sampleShell.can).map((k) => [k, false])) as unknown as ShellData["can"];
const storeShell: ShellData = { ...sampleShell, role: "storekeeper", can: { ...NONE, inventory: true, stockTransfer: true, stockCount: true, stockVoucher: true, stockVoucherPost: true, goodsReceiptPost: true } };

/**
 * A purchase into two warehouses on sample data (T013): form (?quick=1: «اشتريت بضاعة»), invoice (?state=one, cancelled, draft), return, note (?cancelled=1), papers.
 * ?as=store: the storekeeper, who opens no purchase and sees no price.
 */
async function Body({ params, searchParams }: { params: Promise<{ screen: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ screen }, sp] = await Promise.all([params, searchParams]);
  const store = sp.as === "store";
  const shell = store ? storeShell : sampleShell;
  const ctx: SlipCtx = { companyId: ownerCtx.companyId, branch: currentBranchId(sp, shell.branches), branchNames: ownerCtx.branchNames, can: store ? shell.can : { ...shell.can, purchaseInvoice: true, purchaseReturn: true }, allBranches: true, me: store ? storeCtx.me : ownerCtx.me, people: sampleNames.people };
  const { companyId, branch } = ctx;
  const [letterhead, t, tr] = await Promise.all([letterheadFrom(sampleCompany, sampleLogo), getTranslations("purchases.invoice"), getTranslations("purchases.returns")]);
  const warehouses = sampleWarehouses.map((w) => ({ id: w.id, code: w.code, name: w.nameAr, branchId: w.branchId, isDefaultSales: w.code === "MAIN" }));
  const place = documentPlace(sampleShell.branches, branch, "ar");
  const page = (title: string, body: ReactNode, eyebrow: string) => <Stack gap="lg"><PageHeader eyebrow={eyebrow} title={title} />{body}</Stack>;
  const cancelled = sp.cancelled === "1" || sp.state === "cancelled";
  const slips = readSlips(receiptSlips(cancelled)).rows;
  const quick = sp.quick === "1";
  const SCREENS: Record<string, () => ReactNode | Promise<ReactNode>> = {
    form: () => page(t(quick ? "quickTitle" : "draftTitle"), <PurchaseInvoiceForm companyId={companyId} mode={quick ? "quick" : "full"} suppliers={[sampleReceiptSupplier]} warehouses={warehouses} defaultWarehouseId={warehouses[0].id} place={place} boxes={sampleBoxes}
      taxes={[]} usdRate="2600" today="2026-12-27" can={{ manageSuppliers: true, prices: true, itemsManage: true, rateOverride: true, openInvoice: true }} draft={samplePurchase("draft")} />, t("eyebrow")),
    invoice: async () => { const state = sp.state === "one" || sp.state === "cancelled" || sp.state === "draft" ? sp.state : "posted";
      return <Stack gap="lg">{await PurchaseInvoiceView({ companyId, branch, inv: samplePurchase(state), owed: { state: "none" }, usdRate: "2600", today: "2026-12-27", letterhead, can: { post: true, cancel: true, prices: true, items: true, returns: true, pay: true } })}
        {state === "draft" ? null : <DocumentSlips companyId={companyId} branch={branch} slips={state === "one" ? slips.slice(1) : slips} receipts />}</Stack>; },
    return: () => page(tr("newTitleOf", { number: "PUR-MAIN-000207" }), <ReturnForm companyId={companyId} invoice={samplePurchase()} kind="goods" suppliers={[sampleReceiptSupplier]} branches={[]} warehouses={warehouses} defaultWarehouseId="" defaultBranchId={null} place={place} taxes={[]} />, tr("eyebrow")),
    note: () => ReceiptNoteView({ ctx, note: sampleReceipt("back", cancelled), slip: slips[0], letterhead }),
    papers: () => ReceiptPapersView({ ctx, slips: [...slips].reverse(), letterhead, invoiceId: PURCHASE }),
  };
  const render = SCREENS[screen];
  if (!render) notFound();
  return <AppShell logos={shellLogos} data={shell} rate={sampleRate}>{await render()}</AppShell>;
}

export default function ReceiptsPreview({ params, searchParams }: PageProps<"/design/receipts/[screen]">) {
  return <Suspense fallback={null}><DesignGate><Body params={params} searchParams={searchParams} /></DesignGate></Suspense>;
}
