// A supplier's bill for a service of an import (T013 PR 4b), drawn by the server.
import { getLocale, getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { Actions, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { AT_PARAM, hrefWithBranch } from "@/lib/branch/current-branch";
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import type { EntryDistributions } from "@/types/distributions";
import type { ExpenseBill } from "@/types/import-expense";
import type { InvoiceOpen } from "@/types/purchases";
import { DEBT_PARAM, postedDueDate } from "../purchase-model";
import { BillCancel, BillImageLink } from "./BillActions";
import { DistributedNote } from "./DistributedNote";
import { day, money } from "./format";

const cents = (v: number | string) => parseUnits(String(v), 2) ?? BigInt(0);
export async function BillView({ companyId, branch, bill: b, owed, spread, userId, can }: {
  companyId: string; branch: string | null; bill: ExpenseBill; owed: InvoiceOpen; /** what was distributed of it; null: nothing could be yet */ spread: EntryDistributions | "unread" | null; userId: string | null;
  can: { post: boolean; pay: boolean; /** reads payments; journals */ payments: boolean; journals: boolean };
}) {
  const [t, ti, ts, locale] = await Promise.all([getTranslations("purchases.bill"), getTranslations("purchases.invoice"), getTranslations("purchases.status"), getLocale()]);
  const posted = b.status === "posted", total = unitsToFixed(cents(b.amount) + cents(b.tax), 2), cur = b.currency;
  const due = postedDueDate({ number: b.number, dueDate: b.dueDate, invoiceDate: b.date, knownDueDate: b.knownDueDate }, b.supplierTermsDays);
  const open = owed.state === "known" ? owed.open : null;
  const paid = (b.payments?.length ?? 0) > 0, distributed = spread !== null && spread !== "unread" && spread.distributed > 0;
  const n = (v: string, testId?: string) => <bdi dir="ltr" data-testid={testId}>{v}</bdi>;
  return (
    <Stack gap="lg">
      <PageHeader title={t("title", { number: b.number })} actions={<StatusBadge tone={posted ? "posted" : "cancelled"}>{ts(b.status)}</StatusBadge>} />
      {!posted ? <Alert tone="warning"><span data-testid="bill-cancelled-because">{t("cancelledBecause", { date: day(b.cancelDate), reason: b.cancelReason ?? "" })}</span></Alert> : null}
      <FactGrid columns={3} items={[
        { label: ti("supplier"), icon: "user", value: <Link href={hrefWithBranch(`/${companyId}/purchases/suppliers/${b.supplierId}`, branch)}><bdi>{b.supplierName}</bdi></Link> },
        { label: t("kind"), icon: "wallet", value: <bdi>{locale === "en" && b.account.nameEn ? b.account.nameEn : b.account.nameAr}</bdi> },
        { label: t("date"), icon: "calendar", value: n(day(b.date)) },
        ...(b.reference || b.documentDate ? [{ label: ti("supplierInvoiceNo"), icon: "info" as const, value: b.reference ? n(b.reference) : "—", hint: b.documentDate ? `${ti("supplierInvoiceDate")}: ${day(b.documentDate)}` : undefined }] : []),
        ...(due ? [{ label: ti("dueDate"), icon: "calendar" as const, value: n(day(due), "bill-due"), hint: b.knownDueDate && !b.dueDate ? ti("dueFromSupplier") : undefined }] : []),
        { label: t("amount"), icon: "cash", value: n(money(b.amount, cur)), hint: cur === "USD" ? money(b.amountBase) : undefined },
        ...(b.tax > 0 ? [{ label: ti("tax"), icon: "percent" as const, value: n(money(b.tax, cur)), hint: cur === "USD" ? money(b.taxBase) : undefined }] : []),
        { label: ti("total"), icon: "cash", value: n(money(total, cur), "bill-total"), hint: cur === "USD" ? t("atRate", { rate: String(b.exchangeRate) }) : undefined },
      ]} />
      {b.description ? <Text><bdi>{b.description}</bdi></Text> : null}
      {b.hasAttachment ? <Actions><BillImageLink companyId={companyId} expenseId={b.id} /></Actions> : null}
      {posted ? (
        <Stack>
          <Heading>{t("settlement")}</Heading>
          <Text testId="bill-open">{open !== null ? t("paidLeft", { paid: money(unitsToFixed(cents(total) - cents(open), 2), cur), left: money(open, cur) }) : owed.state === "unknown" ? ti("owedFailed") : ti("owedUnknown")}</Text>
          {b.payments?.length ? <DataTable label={t("payments")} rows={b.payments} rowKey={(p) => p.id} columns={[
            { key: "number", header: t("payment"), kind: "name", cell: (p) => (can.payments ? <Link href={hrefWithBranch(`/${companyId}/purchases/payments/${p.id}`, branch)}>{n(p.number)}</Link> : n(p.number)) },
            { key: "date", header: t("date"), cell: (p) => n(day(p.date)) },
            { key: "amount", header: t("settled"), kind: "num", cell: (p) => n(money(p.amount, cur)) },
          ]} /> : null}
        </Stack>
      ) : null}
      {spread ? <DistributedNote companyId={companyId} branch={branch} of={spread} /> : null}
      {can.journals ? <Text variant="meta"><Link href={hrefWithBranch(`/${companyId}/accounting/journals/${b.entryId}`, branch)}>{t("entry")}</Link></Text> : null}
      {posted && can.post && (paid || distributed) ? <Text testId="bill-held">{distributed ? t("heldDistributed") : t("heldPaid")}</Text> : null}
      <Actions>
        {posted && can.pay && (open === null || Number(open) > 0) ? <Button icon="cash" href={hrefWithBranch(`/${companyId}/purchases/payments/new?supplier=${b.supplierId}&${AT_PARAM}=${b.branchId}${owed.state !== "unknown" && owed.debt ? `&${DEBT_PARAM}=${owed.debt}` : ""}`, branch)}>{ti("pay")}</Button> : null}
        {can.post ? <BillCancel companyId={companyId} expenseId={b.id} number={b.number} userId={userId} shown={posted && !paid && !distributed} known={b.cancelRequestId} /> : null}
      </Actions>
    </Stack>
  );
}
