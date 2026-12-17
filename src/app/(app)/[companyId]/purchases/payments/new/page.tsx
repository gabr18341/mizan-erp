import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert } from "@/components/ui/Alert";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { SupplierPaymentForm } from "@/features/purchases/components/SupplierPaymentForm";
import { money } from "@/features/purchases/components/format";
import { purchasesService } from "@/features/purchases/service";
import { salesService } from "@/features/sales/service";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { purchaseShell } from "../../purchases-ctx";

export default function NewPaymentPage({ params, searchParams }: PageProps<"/[companyId]/purchases/payments/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewPayment params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** «سدّد مورداً»: every active supplier (owed or not: an advance is a payment too), those we owe first with what we owe them. */
async function NewPayment({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.purchasePayment);
  if (refusal || !shell) return refusal;
  const [t, suppliers, aging, boxes] = await Promise.all([
    getTranslations("purchases.pay"), purchasesService.suppliers(companyId, { status: "all" }), purchasesService.apAging(companyId), salesService.cashBoxes(companyId),
  ]);
  const owed = new Map((aging?.rows ?? []).map((r) => [r.supplier_id, r]));
  const wanted = typeof sp.supplier === "string" ? sp.supplier : undefined;
  const list = suppliers.filter((s) => s.isActive || owed.has(s.id) || s.id === wanted)
    .sort((a, b) => Number((owed.get(b.id)?.balance ?? 0) > 0) - Number((owed.get(a.id)?.balance ?? 0) > 0))
    .map((s) => {
      const b = owed.get(s.id)?.balance ?? 0;
      return { id: s.id, currency: s.currency, label: b > 0 ? t("owedLabel", { name: s.name, amount: money(b, s.currency) }) : s.name };
    });
  const first = list.find((s) => s.id === wanted)?.id ?? list[0]?.id;
  const items = first ? await purchasesService.supplierDebts(companyId, first) : null;
  const scopedBoxes = shell.allBranches ? boxes : boxes.filter((b) => shell.branches.some((x) => x.id === b.branchId));
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} />
      {!aging ? <Alert tone="info">{t("agingUnknown")}</Alert> : null}
      <SupplierPaymentForm companyId={companyId} suppliers={list} boxes={scopedBoxes} initialSupplier={first} initialItems={items?.ok ? items.data.items : null}
        back={safeReturnPath(sp[RETURN_PARAM], companyId)} />
    </Stack>
  );
}
