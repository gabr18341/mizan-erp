import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Alert } from "@/components/ui/Alert";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { CollectForm } from "@/features/sales/components/CollectForm";
import { money } from "@/features/sales/components/format";
import { salesService } from "@/features/sales/service";
import { getShell } from "../../shell-data";
import { canReadReceipts } from "@/lib/nav/sections";
import { RouteSkeleton } from "@/components/Loaders";
import { currentBranchId } from "@/lib/branch/current-branch";
import { byDocumentBranch, documentPlace } from "@/lib/branch/document-default";
import { RETURN_PARAM, safeReturnPath } from "@/lib/nav/return-path";
import { customerKeywords } from "@/lib/search/customer-keywords";

export default function CollectPage({ params, searchParams }: PageProps<"/[companyId]/sales/collect">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="form" />}>
      <Collect params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Collect({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [t, td, shell] = await Promise.all([getTranslations("sales.collect"), getTranslations("sales.debts"), getShell(companyId)]);
  if (!shell?.can.receiptPost) return <NoPermission />;
  const [aging, boxes] = await Promise.all([salesService.arAging(companyId), salesService.cashBoxes(companyId)]);
  // the customer a link chose (a credit refusal, his page) is read on his own when the aging list stopped before him (review M3)
  const wanted = typeof sp.customer === "string" && /^[0-9a-f-]{36}$/i.test(sp.customer) ? sp.customer : null;
  const rows = aging?.rows ?? [];
  const extra = wanted && aging?.truncated && !rows.some((r) => r.customer_id === wanted) ? (await salesService.customerAging(companyId, wanted))?.row ?? null : null;
  const owing = [...rows, ...(extra ? [extra] : [])].filter((r) => r.balance > 0);
  // read for the debtors shown, not from the pickers' list: a stopped debtor, or one past its first 2,000 customers, is found by his numbers too
  const numbers = await salesService.customerNumbers(companyId, owing.map((r) => r.customer_id));
  const debtors = owing.map((r) => ({
    id: r.customer_id, currency: r.currency, code: r.code, keywords: customerKeywords(numbers.get(r.customer_id) ?? {}), label: `${r.name} — ${t("owes", { amount: money(String(r.balance), r.currency) })}`,
  }));
  // the first customer's open debts (N6 contract: report_ar_aging {customer_id} items); another one is read when chosen
  const first = debtors.find((d) => d.id === wanted)?.id ?? debtors[0]?.id;
  const firstItems = first ? (await salesService.customerAging(companyId, first))?.row?.items ?? null : undefined;
  const current = currentBranchId(sp, shell.branches);
  const place = documentPlace(shell.branches, current, await getLocale());
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} />
      {aging?.truncated ? <Alert tone="info">{td("truncated", { count: rows.length })}</Alert> : null}
      {/* T7-F fix 1: keyed on ?customer=: «حصّل» from customer B after A (same page, kept alive) opens on B, never records B's payment for A */}
      <CollectForm key={typeof sp.customer === "string" ? sp.customer : ""} canOpenReceipt={canReadReceipts(shell.can)} companyId={companyId} debtors={debtors}
        boxes={byDocumentBranch(boxes, (b) => b.branchId, shell.branches, current)} place={place} initialItems={firstItems} initialCustomer={typeof sp.customer === "string" ? sp.customer : undefined}
        back={safeReturnPath(sp[RETURN_PARAM], companyId)} />
    </Stack>
  );
}
