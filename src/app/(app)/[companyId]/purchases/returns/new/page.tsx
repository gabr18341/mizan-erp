import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert } from "@/components/ui/Alert";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { ReturnForm } from "@/features/purchases/components/ReturnForm";
import { purchasesService } from "@/features/purchases/service";
import { salesService } from "@/features/sales/service";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { purchaseShell } from "../../purchases-ctx";

export default function NewReturnPage({ params, searchParams }: PageProps<"/[companyId]/purchases/returns/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewReturn params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** A goods return or a credit note on an invoice (?invoice=, ?kind=price_credit), or a credit note on a supplier's account. */
async function NewReturn({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.purchaseReturn);
  if (refusal || !shell) return refusal;
  const invoiceId = typeof sp.invoice === "string" && z.uuid().safeParse(sp.invoice).success ? sp.invoice : null;
  const [t, invoice, suppliers, taxes] = await Promise.all([
    getTranslations("purchases.returns"), invoiceId ? purchasesService.invoice(companyId, invoiceId) : null,
    purchasesService.suppliers(companyId, { status: "all" }), salesService.taxes(companyId),
  ]);
  if (invoiceId && !invoice) notFound();
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={invoice ? t("newTitleOf", { number: invoice.number ?? "" }) : t("newCreditTitle")} intro={t("newIntro")} />
      {invoice && invoice.status !== "posted" ? <Alert tone="warning">{t("notPosted")}</Alert> : (
        <ReturnForm companyId={companyId} invoice={invoice} kind={sp.kind === "price_credit" ? "price_credit" : "goods"} suppliers={suppliers} taxes={taxes}
          branches={shell.branches.filter((b) => b.isActive).map((b) => ({ id: b.id, name: b.nameAr }))} back={safeReturnPath(sp[RETURN_PARAM], companyId)} />
      )}
    </Stack>
  );
}
