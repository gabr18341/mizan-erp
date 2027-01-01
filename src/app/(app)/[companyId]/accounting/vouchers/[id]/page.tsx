import { getLocale, getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPermission } from "@/components/NoPermission";
import { FactGrid } from "@/components/ui/FactGrid";
import { NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { PageHeader, Text } from "@/components/ui/text";
import { VoucherPrint } from "@/features/accounting/components/VoucherPrint";
import { expenseLabel } from "@/features/accounting/components/expense-kinds";
import { fmt, fmtDate } from "@/features/accounting/components/format";
import { accountingService } from "@/features/accounting/service";
import { DistributedNote } from "@/features/purchases/components/DistributedNote";
import { purchasesService } from "@/features/purchases/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { companyLetterhead } from "../../../print-letterhead";
import { getShell } from "../../../shell-data";

export default function VoucherPage({ params, searchParams }: PageProps<"/[companyId]/accounting/vouchers/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Voucher params={params} searchParams={searchParams} />
    </Suspense>
  );
}

/** One voucher that settles no party's account, and its paper (T009). Who records expenses only opens his expenses (his «آخر العمليات» links here). */
async function Voucher({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const { companyId, id } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.vouchers && !shell?.can.expense) return <NoPermission />;
  if (!z.uuid().safeParse(id).success) notFound();
  const [t, te, tp, locale, v, accounts] = await Promise.all([getTranslations("accounting"), getTranslations("expense"), getTranslations("printDoc"), getLocale(),
    accountingService.voucher(companyId, id), accountingService.listAccounts(companyId)]);
  if (!v || (!shell.can.vouchers && v.type !== "expense")) notFound();
  const letterhead = await companyLetterhead(companyId, { seller: v.sellerSnapshot, branchId: v.branchId });
  const acc = accounts.find((a) => a.id === v.counterAccountId);
  // T013 PR 4a: what became of an import expense, only for who sees costs
  const spread = v.status === "posted" && v.entryId && acc?.importBasis && shell.can.costView && (shell.can.purchaseInvoice || shell.can.purchaseOrder) ? await purchasesService.entryDistributions(companyId, v.entryId) : null;
  const account = v.type === "expense" ? expenseLabel(acc, te, locale) : acc ? (locale === "en" && acc.nameEn ? acc.nameEn : acc.nameAr) : "";
  const state = t(`status.${v.status}`);
  return (
    <Stack gap="lg">
      <NoPrint>
        <Stack gap="lg">
          <PageHeader title={<>{t(`vouchers.types.${v.type}`)} {v.number ? <bdi dir="ltr">{v.number}</bdi> : null}</>} actions={<>
            <StatusBadge tone={v.status}>{state}</StatusBadge>
            {v.status !== "draft" ? <PrintAction label={tp("print")} paper="a4" scope="document" running={[v.status === "posted" ? null : state, v.number].filter(Boolean).join(" · ")} /> : null}
          </>} />
          <FactGrid columns={3} items={[
            { label: t("vouchers.date"), icon: "calendar", value: <bdi dir="ltr">{fmtDate(v.voucherDate)}</bdi> },
            { label: t("vouchers.amount"), icon: "cash", value: <bdi dir="ltr">{fmt(v.amount, "accountant", v.currency)} {v.currency}</bdi> },
            { label: t(v.type === "transfer" ? "vouchers.fromBox" : "vouchers.box"), icon: "bank", value: <bdi>{v.boxName ?? "—"}</bdi> },
            ...(v.toBoxName ? [{ label: t("vouchers.toBox"), icon: "bank" as const, value: <bdi>{v.toBoxName}</bdi> }] : []),
            ...(v.counterpartyName ? [{ label: t(v.type === "receipt" ? "vouchers.payer" : "vouchers.payee"), icon: "user" as const, value: <bdi>{v.counterpartyName}</bdi> }] : []),
            ...(account ? [{ label: v.type === "expense" ? te("kind") : t("vouchers.counter"), icon: "tree" as const, value: <bdi>{account}</bdi> }] : []),
            ...(v.reference ? [{ label: t("vouchers.reference"), icon: "info" as const, value: <bdi dir="ltr">{v.reference}</bdi> }] : []),
          ]} />
          {spread ? <DistributedNote companyId={companyId} branch={currentBranchId(await searchParams, shell.branches)} of={spread} /> : null}
          {v.notes ? <Text variant="meta">{v.notes}</Text> : null}
          {v.cancelReason ? <Text variant="meta">{t("vouchers.cancelReason")}: <bdi>{v.cancelReason}</bdi></Text> : null}
        </Stack>
      </NoPrint>
      <VoucherPrint voucher={v} account={account} letterhead={letterhead} />
    </Stack>
  );
}
