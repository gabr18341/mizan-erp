import { getLocale, getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert } from "@/components/ui/Alert";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { defaultWarehouseId } from "@/features/inventory/components/stock/default-warehouse";
import { ReturnForm } from "@/features/purchases/components/ReturnForm";
import { purchasesService } from "@/features/purchases/service";
import { salesService } from "@/features/sales/service";
import { currentBranchId, documentBranchId } from "@/lib/branch/current-branch";
import { documentPlace } from "@/lib/branch/document-default";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { purchaseShell } from "../../purchases-ctx";

export default function NewReturnPage({ params, searchParams }: PageProps<"/[companyId]/purchases/returns/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewReturn params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** A goods return or a credit note on an invoice (?invoice=, ?kind=price_credit), or without one: a credit note, or goods (?kind=goods). */
async function NewReturn({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.purchaseReturn);
  if (refusal || !shell) return refusal;
  const invoiceId = typeof sp.invoice === "string" && z.uuid().safeParse(sp.invoice).success ? sp.invoice : null;
  const [t, tr, invoice, suppliers, taxes, warehouses] = await Promise.all([
    getTranslations("purchases.returns"), getTranslations("purchases.receipt"), invoiceId ? purchasesService.invoice(companyId, invoiceId) : null,
    purchasesService.suppliers(companyId, { status: "all" }), salesService.taxes(companyId), salesService.warehouses(companyId),
  ]);
  const scoped = shell.allBranches ? warehouses : warehouses.filter((w) => shell.branches.some((b) => b.id === w.branchId));
  const current = currentBranchId(sp, shell.branches);
  // with an invoice: goods unless ?kind=price_credit; without one: a credit note unless ?kind=goods (a goods return without an invoice)
  const kind = invoice ? (sp.kind === "price_credit" ? "price_credit" : "goods") : sp.kind === "goods" ? "goods" : "price_credit";
  if (invoiceId && !invoice) notFound();
  const place = documentPlace(shell.branches, current, await getLocale());
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={invoice ? t("newTitleOf", { number: invoice.number ?? "" }) : kind === "goods" ? t("newGoodsTitle") : t("newCreditTitle")} intro={t("newIntro")} />
      {invoice && invoice.status !== "posted" ? <Alert tone="warning">{t("notPosted")}</Alert>
        // T013: received by notes: refused here, not after the person has written all of it
        : invoice?.receiptMode === "later" ? <Alert tone="info">{tr("noReturns")}</Alert> : (
        // T7-F fix 1: keyed on the invoice and kind the address names: another invoice's return on the kept-alive page starts from that invoice
        <ReturnForm key={`${invoiceId ?? ""}:${kind}`} companyId={companyId} invoice={invoice} kind={kind} suppliers={suppliers} taxes={taxes} warehouses={scoped}
          defaultWarehouseId={defaultWarehouseId(scoped, shell.branches, current)} place={place} defaultBranchId={documentBranchId(current, shell.branches)}
          branches={shell.branches.filter((b) => b.isActive).map((b) => ({ id: b.id, name: b.nameAr }))} back={safeReturnPath(sp[RETURN_PARAM], companyId)} />
      )}
    </Stack>
  );
}
