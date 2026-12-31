import { getLocale, getTranslations } from "next-intl/server";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { withReturn } from "@/lib/nav/return-path";
import { countryName } from "@/lib/text/countries";
import type { PartyCategory } from "@/types/party";
import type { ApAgingRow, OrderRow, PurchaseInvoiceRow, ReturnRow, SupplierPaymentRow, SupplierRow } from "@/types/purchases";
import { postedDueDate } from "../purchase-model";
import { ReceiptBadge } from "./ReceiptBadge";
import { day, money } from "./format";
import { BranchEmpty } from "@/components/BranchNote";
import type { BranchScope } from "@/lib/branch/list-scope";

const tone = (s: string) => (s === "posted" || s === "received" ? "posted" : s === "cancelled" || s === "closed" ? "cancelled" : s === "draft" ? "draft" : "neutral");

/** The suppliers: name (his card), code, phone, tax number (M6), currency, terms, and what we owe him when the page read the aging (cost view). */
export async function SuppliersTable({ companyId, rows, balances, back, branch, categories }: { branch: string | null; companyId: string; categories: PartyCategory[]; rows: SupplierRow[]; balances?: Map<string, number>; back?: string | null }) {
  const [t, locale] = await Promise.all([getTranslations("purchases.suppliers"), getLocale()]);
  const categoryName = new Map(categories.map((g) => [g.id, locale === "en" && g.nameEn ? g.nameEn : g.nameAr]));
  const base = `/${companyId}/purchases/suppliers`;
  return (
    <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `supplier-${r.code}` })}
      rowState={(r) => (r.isActive ? undefined : "inactive")} columns={[
        { key: "name", header: t("name"), kind: "name", cell: (r) => <Link href={hrefWithBranch(withReturn(`${base}/${r.id}`, back), branch)}><bdi>{r.name}</bdi></Link> },
        { key: "code", header: t("code"), cell: (r) => <bdi dir="ltr">{r.code}</bdi> },
        { key: "phone", header: t("phone"), cell: (r) => (r.phone ? <bdi dir="ltr">{r.phone}</bdi> : "—") },
        { key: "tax", header: t("taxNumber"), cell: (r) => (r.taxNumber ? <bdi dir="ltr">{r.taxNumber}</bdi> : "—") },
        { key: "kind", header: t("kind"), hidden: !rows.some((r) => r.supplierKind || r.country), cell: (r) => [r.supplierKind ? t(r.supplierKind === "local" ? "kindLocal" : "kindImported") : "", r.country ? countryName(r.country, locale) : ""].filter(Boolean).join(" · ") || "—" },
        { key: "category", header: t("category"), hidden: !rows.some((r) => r.categoryId), cell: (r) => (r.categoryId ? categoryName.get(r.categoryId) ?? "—" : "—") },
        { key: "currency", header: t("currency"), cell: (r) => <bdi dir="ltr">{r.currency}</bdi> },
        { key: "terms", header: t("terms"), kind: "num", cell: (r) => (r.paymentTermsDays === null ? "—" : t("days", { count: r.paymentTermsDays })) },
        ...(balances ? [{ key: "balance", header: t("balance"), kind: "num" as const, cell: (r: SupplierRow) => {
          const b = balances.get(r.id);
          return b ? <bdi dir="ltr">{money(b, r.currency)}</bdi> : "—";
        } }] : []),
        { key: "state", header: t("state"), cell: (r) => <StatusBadge tone={r.isActive ? "posted" : "neutral"}>{r.isActive ? t("active") : t("inactive")}</StatusBadge> },
      ]} />
  );
}

export async function InvoicesTable({ companyId, rows, branch, scope, drafts = false, unreceived = false }: { branch: string | null; scope?: BranchScope | null; companyId: string; rows: PurchaseInvoiceRow[]; drafts?: boolean; /** T013: the list of those still to receive */ unreceived?: boolean }) {
  const [t, ts] = await Promise.all([getTranslations("purchases.invoices"), getTranslations("purchases.status")]);
  if (rows.length === 0) return <BranchEmpty scope={scope}>{drafts ? t("noDrafts") : unreceived ? t("noUnreceived") : t("empty")}</BranchEmpty>;
  return (
    <DataTable label={drafts ? t("drafts") : t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `pinv-${r.number ?? r.id}` })} columns={[
      { key: "number", header: t("number"), kind: "name", cell: (r) => <Link href={hrefWithBranch(`/${companyId}/purchases/invoices/${r.id}`, branch)}><bdi dir="ltr">{r.number ?? t("draft")}</bdi></Link> },
      { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.invoiceDate ?? r.createdAt)}</bdi> },
      // M2: the stored due date; a draft without one is automatic (set at post); posted without one (a supplier without terms at its post):
      // the invoice date + his terms now, as the aging counts it; a cancelled draft: none
      { key: "due", header: t("due"), cell: (r) => {
        if (r.status === "draft") return r.dueDate ? <bdi dir="ltr">{day(r.dueDate)}</bdi> : t("dueAuto");
        const due = postedDueDate(r, r.supplierTermsDays);
        return due ? <bdi dir="ltr">{day(due)}</bdi> : "—";
      } },
      { key: "supplier", header: t("supplier"), cell: (r) => <bdi>{r.supplierName}</bdi> },
      { key: "supplierDate", header: t("supplierDate"), hidden: !rows.some((r) => r.supplierInvoiceDate), cell: (r) => (r.supplierInvoiceDate ? <bdi dir="ltr">{day(r.supplierInvoiceDate)}</bdi> : "—") },
      { key: "ref", header: t("supplierNo"), cell: (r) => (r.supplierInvoiceNo ? <bdi dir="ltr">{r.supplierInvoiceNo}</bdi> : "—") },
      { key: "total", header: t("total"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.total, r.currency)}</bdi> },
      { key: "status", header: t("status"), cell: (r) => <StatusBadge tone={tone(r.status)}>{ts(r.status)}</StatusBadge> },
      // T013: only when one of them is received later
      { key: "receipt", header: t("receipt"), hidden: !rows.some((r) => r.receipt), cell: (r) => (r.receipt ? <ReceiptBadge state={r.receipt} /> : "—") },
    ]} />
  );
}

export async function OrdersTable({ companyId, rows, branch, scope }: { branch: string | null; scope?: BranchScope | null; companyId: string; rows: OrderRow[] }) {
  const [t, ts] = await Promise.all([getTranslations("purchases.orders"), getTranslations("purchases.status")]);
  if (rows.length === 0) return <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty>;
  return (
    <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `po-${r.number}` })} columns={[
      { key: "number", header: t("number"), kind: "name", cell: (r) => <Link href={hrefWithBranch(`/${companyId}/purchases/orders/${r.id}`, branch)}><bdi dir="ltr">{r.number}</bdi></Link> },
      { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.orderDate)}</bdi> },
      { key: "supplier", header: t("supplier"), cell: (r) => <bdi>{r.supplierName}</bdi> },
      { key: "expected", header: t("expected"), cell: (r) => (r.expectedDate ? <bdi dir="ltr">{day(r.expectedDate)}</bdi> : "—") },
      { key: "source", header: t("source"), cell: (r) => t(`sourceKind.${r.source}`) },
      { key: "status", header: t("status"), cell: (r) => <StatusBadge tone={tone(r.status)}>{ts(r.status)}</StatusBadge> },
    ]} />
  );
}

export async function ReturnsTable({ companyId, rows, branch, scope }: { branch: string | null; scope?: BranchScope | null; companyId: string; rows: ReturnRow[] }) {
  const t = await getTranslations("purchases.returns");
  if (rows.length === 0) return <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty>;
  return (
    <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `pret-${r.number}` })} columns={[
      { key: "number", header: t("number"), kind: "name", cell: (r) => <Link href={hrefWithBranch(`/${companyId}/purchases/returns/${r.id}`, branch)}><bdi dir="ltr">{r.number}</bdi></Link> },
      { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.returnDate)}</bdi> },
      { key: "kind", header: t("kind"), cell: (r) => t(`kindName.${r.kind}`) },
      { key: "supplier", header: t("supplier"), cell: (r) => <bdi>{r.supplierName}</bdi> },
      { key: "invoice", header: t("invoice"), cell: (r) => (r.originalNumber ? <bdi dir="ltr">{r.originalNumber}</bdi> : "—") },
      { key: "total", header: t("total"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.total, r.currency)}</bdi> },
      // T013: only a claim's credit note is ever cancelled, with the settlement that made it
      { key: "status", header: t("status"), hidden: !rows.some((r) => r.cancelled), cell: (r) => <StatusBadge tone={r.cancelled ? "cancelled" : "posted"}>{t(r.cancelled ? "cancelled" : "posted")}</StatusBadge> },
    ]} />
  );
}

export async function PaymentsTable({ companyId, rows, branch, scope }: { branch: string | null; scope?: BranchScope | null; companyId: string; rows: SupplierPaymentRow[] }) {
  const [t, ts] = await Promise.all([getTranslations("purchases.payments"), getTranslations("purchases.status")]);
  if (rows.length === 0) return <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty>;
  return (
    <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `spay-${r.number ?? r.id}` })} columns={[
      { key: "number", header: t("number"), kind: "name", cell: (r) => <Link href={hrefWithBranch(`/${companyId}/purchases/payments/${r.id}`, branch)}><bdi dir="ltr">{r.number ?? "—"}</bdi></Link> },
      { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{day(r.date)}</bdi> },
      { key: "supplier", header: t("supplier"), cell: (r) => <bdi>{r.supplierName}</bdi> },
      { key: "amount", header: t("amount"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.amount, r.currency)}</bdi> },
      { key: "discount", header: t("discount"), kind: "num", cell: (r) => (r.discount ? <bdi dir="ltr">{money(r.discount, r.currency)}</bdi> : "—") },
      { key: "status", header: t("status"), cell: (r) => <StatusBadge tone={tone(r.status)}>{ts(r.status)}</StatusBadge> },
    ]} />
  );
}

/**
 * «علينا للموردين» (PRD 07 §5): who we owe, how much, how much is overdue or due within 7 days, with «سدّد» per supplier for a member who
 * pays (purchases.payment.post). Amounts in each supplier's currency, never summed across currencies.
 */
export async function PayablesTable({ companyId, rows, canPay, back, branch, scope }: {
  /** the list is narrowed to the shell's branch: its empty state says so (rule R42) */
  scope?: BranchScope | null;
  companyId: string; rows: ApAgingRow[]; canPay: boolean; back: string;
  /** the shell's current branch: «سدّد» opens the payment in it (R42) */
  branch: string | null;
}) {
  const t = await getTranslations("purchases.payables");
  const owed = rows.filter((r) => r.balance > 0 || r.advance > 0);
  if (owed.length === 0) return <BranchEmpty scope={scope}>{t("empty")}</BranchEmpty>;
  return (
    <DataTable label={t("title")} rows={owed} rowKey={(r) => r.supplier_id} rowAttrs={(r) => ({ "data-testid": `payable-${r.code}` })} columns={[
      { key: "name", header: t("supplier"), kind: "name", cell: (r) => <Link href={hrefWithBranch(`/${companyId}/purchases/suppliers/${r.supplier_id}`, branch)}><bdi>{r.name}</bdi></Link> },
      { key: "balance", header: t("balance"), kind: "num", cellTestId: (r) => `payable-balance-${r.code}`, cell: (r) => <bdi dir="ltr">{money(r.balance, r.currency)}</bdi> },
      { key: "due7", header: t("due7"), kind: "num", cell: (r) => (r.due_7d ? <bdi dir="ltr">{money(r.due_7d, r.currency)}</bdi> : "—") },
      { key: "overdue", header: t("overdue"), kind: "num", cellTone: (r) => (r.overdue > 0 ? "bad" : undefined), cell: (r) => (r.overdue ? <bdi dir="ltr">{money(r.overdue, r.currency)}</bdi> : "—") },
      { key: "advance", header: t("advance"), kind: "num", cell: (r) => (r.advance ? <bdi dir="ltr">{money(r.advance, r.currency)}</bdi> : "—") },
      { key: "pay", header: t("pay"), kind: "actions", hidden: !canPay, cell: (r) => (r.balance > 0
        ? <Button variant="ghost" icon="cash" href={hrefWithBranch(withReturn(`/${companyId}/purchases/payments/new?supplier=${r.supplier_id}`, back), branch)}>{t("payOf", { name: r.name })}</Button> : "") },
    ]} />
  );
}
