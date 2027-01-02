import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { Alert } from "@/components/ui/Alert";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { SupplierPaymentForm } from "@/features/purchases/components/SupplierPaymentForm";
import { money } from "@/features/purchases/components/format";
import { DEBT_PARAM } from "@/features/purchases/purchase-model";
import { purchasesService } from "@/features/purchases/service";
import { BANK_CHANGE_DAYS, bankChangeNotice, zonedDay } from "@/features/purchases/supplier-identity-model";
import { salesService } from "@/features/sales/service";
import { byDocumentBranch, documentPlace, startBranchId } from "@/lib/branch/document-default";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { purchaseShell } from "../../purchases-ctx";
import { currentBranchId } from "@/lib/branch/current-branch";

export default function NewPaymentPage({ params, searchParams }: PageProps<"/[companyId]/purchases/payments/new">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <NewPayment params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/**
 * «سدّد مورداً»: every active supplier (owed or not: an advance is a payment too), those we owe first with what we owe them. M6: a supplier
 * whose bank data was entered or changed in the last 30 days carries the day, the member (their e-mail, else their role: the owner) and
 * the data now (supplier_bank: the payer holds purchases.payment.post); the form warns of a change and says a first entry calmly before
 * the payment (it never refuses it).
 */
async function NewPayment({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const { shell, refusal } = await purchaseShell(companyId, (c) => !!c.purchasePayment);
  if (refusal || !shell) return refusal;
  const now = new Date();
  const [t, roles, suppliers, aging, boxes, banks, zone] = await Promise.all([
    getTranslations("purchases.pay"), getTranslations("roles"), purchasesService.suppliers(companyId, { status: "all" }), purchasesService.apAging(companyId), salesService.cashBoxes(companyId),
    purchasesService.supplierBanks(companyId, { changedSince: new Date(now.getTime() - BANK_CHANGE_DAYS * 86_400_000).toISOString() }),
    purchasesService.companyZone(companyId),
  ]);
  const owed = new Map((aging?.rows ?? []).map((r) => [r.supplier_id, r]));
  const wanted = typeof sp.supplier === "string" ? sp.supplier : undefined;
  const list = suppliers.filter((s) => s.isActive || owed.has(s.id) || s.id === wanted)
    .sort((a, b) => Number((owed.get(b.id)?.balance ?? 0) > 0) - Number((owed.get(a.id)?.balance ?? 0) > 0))
    .map((s) => {
      const b = owed.get(s.id)?.balance ?? 0;
      const bank = banks.get(s.id);
      const notice = bankChangeNotice(bank, now, { roleLabel: (r) => (roles.has(r) ? roles(r) : r) });
      return {
        id: s.id, currency: s.currency, label: b > 0 ? t("owedLabel", { name: s.name, amount: money(b, s.currency) }) : s.name,
        ...(notice && bank ? { bankChange: { kind: notice.kind, day: zonedDay(notice.at, zone), by: notice.by, bankName: bank.bankName, accountNo: bank.bankAccountNo, iban: bank.iban } } : {}),
      };
    });
  const first = list.find((s) => s.id === wanted)?.id ?? list[0]?.id;
  const items = first ? await purchasesService.supplierDebts(companyId, first) : null;
  // an invoice's «سدّد» opens it for the invoice's branch (?at=), which may not be the shell's
  const current = startBranchId(sp, shell.branches);
  const place = documentPlace(shell.branches, current, await getLocale(), currentBranchId(sp, shell.branches));
  const scopedBoxes = byDocumentBranch(shell.allBranches ? boxes : boxes.filter((b) => shell.branches.some((x) => x.id === b.branchId)), (b) => b.branchId,
    shell.branches, current);
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} />
      {!aging ? <Alert tone="info">{t("agingUnknown")}</Alert> : null}
      {/* T7-F fix 1: keyed on ?supplier= (the address, not the list's first): another supplier's «ادفع» on the kept-alive page opens on him */}
      <SupplierPaymentForm key={wanted ?? ""} companyId={companyId} suppliers={list} boxes={scopedBoxes} place={place} initialSupplier={first} initialItems={items?.ok ? items.data.items : null}
        document={z.uuid().safeParse(sp[DEBT_PARAM]).data}
        back={safeReturnPath(sp[RETURN_PARAM], companyId)} />
    </Stack>
  );
}
