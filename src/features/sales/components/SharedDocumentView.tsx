import { createTranslator } from "next-intl";
import { getLocale, getTranslations } from "next-intl/server";
import arMessages from "@/i18n/ar.json";
import enMessages from "@/i18n/en.json";
import type { ReactNode } from "react";
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import { Alert } from "@/components/ui/Alert";
import { Amount } from "@/components/ui/Amount";
import { DataTable } from "@/components/ui/DataTable";
import type { Column } from "@/components/ui/DataTable";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { NoPrint, Stack } from "@/components/ui/layout";
import { DescriptionList } from "@/components/ui/List";
import { PrintAction } from "@/components/ui/PrintAction";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { formatMoney } from "@/lib/money";
import type { Currency, SharedDocument, SharedLine, SharedPayslip, SharedPurchaseOrder, SharedStatement } from "@/types/share";
import { SharedOrderView } from "@/features/purchases/components/SharedOrderView";
import { SharedPayslipView } from "@/features/hr/components/SharedPayslipView";
import { SharedCompanyIdentity } from "./SharedCompanyIdentity";
import { SharedStatementView } from "./SharedStatementView";
import { sharedCompanyLines } from "./shared-company";
import { partySnapshot } from "@/types/party";

/** A4 portrait: an invoice, a return or a receipt is a portrait page (reports print landscape). */
const DOCUMENT_PAGE_CSS = "size: A4 portrait; margin: 14mm;";

// JSON numbers of numeric columns, formatted through their string form (no float arithmetic anywhere on this page)
const money = (v: number, currency: Currency) => formatMoney(String(v), currency, { audience: "merchant" }).split(" ")[0];
const qty = (v: number) => {
  const [int, frac = ""] = String(v).split(".");
  const f = frac.replace(/0+$/, "");
  return int.replace(/\B(?=(\d{3})+(?!\d))/g, ",") + (f ? `.${f}` : "");
};
const date = (v: string) => {
  const [y, m, d] = v.slice(0, 10).split("-");
  return `${d}/${m}/${y}`;
};

/**
 * The document of a public share link, read-only and printable (PRD 04 §6). Server-rendered: only the print button runs in the browser.
 * It shows what public_document_view returns and nothing else (no id, no cost).
 */
export async function SharedDocumentView({ doc: shared, both = false }: { doc: SharedDocument; both?: boolean }) {
  // a purchase order goes to a supplier: no prices, no totals (T005 Task 11, carry 3)
  if (shared.type === "purchase_order") return <SharedOrderView doc={shared} both={both} />;
  // a statement is a frozen copy of one customer's account (T7-C)
  if (shared.type === "customer_statement") return <SharedStatementView doc={shared} both={both} />;
  // a payslip goes to one employee: his pay only (T005 Task 12, carry 5)
  if (shared.type === "payslip") return <SharedPayslipView doc={shared} both={both} />;
  const doc = shared;
  const [tHere, locale] = await Promise.all([getTranslations("share"), getLocale()]);
  // the request loads only its own language's messages, so the two catalogs are read directly here
  const tAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "share" });
  const tEn = createTranslator({ locale: "en", messages: enMessages, namespace: "share" });
  const en = locale === "en";
  // «عربي + English» (?lang=both): every label in both languages, item names too when the item has an English name
  const t = (both ? (k: Parameters<typeof tAr>[0]) => `${tAr(k)} · ${tEn(k)}` : tHere) as T;
  const d = doc.document;
  const cur = d.currency;
  const cancelled = d.status === "cancelled";
  const expired = doc.type === "sales_quote" && doc.document.expired;
  const branchName = doc.branch ? (en && doc.branch.name_en ? doc.branch.name_en : doc.branch.name_ar) : null;
  const branchLine = [branchName, doc.branch?.address, doc.branch?.phone].filter(Boolean).join(" · ");
  // M3: the company's legal name (else its name), tax number, commercial registration and contact, when set
  const seller = sharedCompanyLines(doc.company, { en, both });

  const facts: { term: string; value: ReactNode }[] = [{ term: t("date"), value: <bdi dir="ltr">{date(d.date)}</bdi> }];
  if (doc.customer) facts.push({ term: t("customer"), value: <bdi>{doc.customer.name}</bdi> });
  // M7: the buyer's tax number and registration as the document was issued, when sent and set (T7-A3b: a sales invoice only, any customer type)
  const buyer = partySnapshot(doc.customer);
  if (buyer?.taxNumber) facts.push({ term: t("customerTaxNumber"), value: <bdi dir="ltr">{buyer.taxNumber}</bdi> });
  if (buyer?.commercialRegistration) facts.push({ term: t("customerCommercialRegistration"), value: <bdi dir="ltr">{buyer.commercialRegistration}</bdi> });
  if (doc.type === "sales_invoice" && doc.document.due_date) facts.push({ term: t("dueDate"), value: <bdi dir="ltr">{date(doc.document.due_date)}</bdi> });
  // a quote: until when its prices hold (the company's calendar, judged on the server: Review Focus 1)
  if (doc.type === "sales_quote" && doc.document.valid_until) facts.push({ term: t("validUntil"), value: <bdi dir="ltr">{date(doc.document.valid_until)}</bdi> });
  if (doc.type === "sales_return" && doc.document.original_number) facts.push({ term: t("originalInvoice"), value: <bdi dir="ltr">{doc.document.original_number}</bdi> });
  if (doc.type === "customer_receipt") {
    facts.push({ term: t("method"), value: t(`methods.${doc.document.method}`) });
    if (doc.document.reference) facts.push({ term: t("reference"), value: <bdi>{doc.document.reference}</bdi> });
  }

  return (
    <Stack gap="lg">
      <PageHeader
        eyebrow={<bdi>{seller.title}</bdi>}
        title={<>{t(`kind.${doc.type}`)} <bdi dir="ltr">{d.number}</bdi></>}
        intro={branchLine ? <bdi>{branchLine}</bdi> : undefined}
        actions={<NoPrint><PrintAction label={t("print")} pageCss={DOCUMENT_PAGE_CSS} /></NoPrint>}
      />
      <SharedCompanyIdentity lines={seller} both={both} />
      {cancelled ? (
        <Alert tone="warning">
          <StatusBadge tone="cancelled">{t("cancelled")}</StatusBadge> {t("cancelledNotice")}
        </Alert>
      ) : null}
      {expired ? (
        <Alert tone="warning">
          <StatusBadge tone="cancelled">{t("expired")}</StatusBadge> {t("expiredNotice")}
        </Alert>
      ) : null}
      <DescriptionList items={facts} />

      {doc.type === "customer_receipt" ? (
        <Stack>
          <Text variant="label">{t("amount")}</Text>
          <Amount value={money(doc.document.amount, cur)} currency={cur} large />
          {doc.allocations.length > 0 ? (
            <>
              <Heading>{t("allocationsLabel")}</Heading>
              <DataTable
                label={t("allocationsLabel")}
                rows={doc.allocations}
                rowKey={(a) => a.number}
                columns={[
                  { key: "number", header: t("invoice"), kind: "name", rowHeader: true, cell: (a) => <bdi dir="ltr">{a.number}</bdi> },
                  { key: "amount", header: t("amount"), kind: "num", cell: (a) => <Amount value={money(a.amount, a.currency)} currency={a.currency} /> },
                ]}
              />
            </>
          ) : null}
          {/* the earlier debts it settled by name (an opening balance, an older debt): never called a credit on the account (N6) */}
          {(doc.debit_allocations?.length ?? 0) > 0 ? (
            <>
              <Heading>{t("debtsLabel")}</Heading>
              <DataTable
                label={t("debtsLabel")}
                rows={(doc.debit_allocations ?? []).map((a, i) => ({ ...a, key: String(i) }))}
                rowKey={(a) => a.key}
                columns={[
                  { key: "kind", header: t("debt"), kind: "name", rowHeader: true,
                    cell: (a) => <>{t(`debtKind.${a.kind}`)}{a.reference ? <> · <bdi>{a.reference}</bdi></> : null}</> },
                  { key: "date", header: t("date"), cell: (a) => <bdi dir="ltr">{date(a.date)}</bdi> },
                  { key: "amount", header: t("amount"), kind: "num", cell: (a) => <Amount value={money(a.amount, a.currency)} currency={a.currency} /> },
                ]}
              />
            </>
          ) : null}
          {onAccountOf(doc) !== null && Number(onAccountOf(doc)) > 0 ? (
            <Text>{t("onAccountLeft")}: <Amount value={money(Number(onAccountOf(doc)), cur)} currency={cur} /></Text>
          ) : doc.allocations.length === 0 && (doc.debit_allocations?.length ?? 0) === 0 && onAccountOf(doc) === null ? (
            // an older server sends neither: what the receipt settled is not known here
            <Text variant="meta">{t("onAccount")}</Text>
          ) : null}
        </Stack>
      ) : (
        <Lines lines={doc.lines} currency={cur} en={en} both={both} t={t} />
      )}

      {doc.type !== "customer_receipt" ? (
        <Stack>
          <Heading>{t("totalsLabel")}</Heading>
          <DescriptionList items={totals(doc, t)} />
        </Stack>
      ) : null}

      {/* a quote has no payments */}
      {(doc.type === "sales_invoice" || doc.type === "sales_return") && doc.payments.length > 0 ? (
        <Stack>
          <Heading>{t("paymentsLabel")}</Heading>
          <DataTable
            label={t("paymentsLabel")}
            rows={doc.payments.map((p, n) => ({ ...p, n }))}
            rowKey={(p) => String(p.n)}
            columns={[
              { key: "method", header: t("method"), kind: "name", rowHeader: true, cell: (p) => t(`methods.${p.method}`) },
              { key: "amount", header: t("amount"), kind: "num", cell: (p) => <Amount value={money(p.amount, p.currency)} currency={p.currency} /> },
            ]}
          />
        </Stack>
      ) : null}

      {"notes" in d && d.notes ? <DescriptionList items={[{ term: t("notes"), value: <bdi>{d.notes}</bdi> }]} /> : null}
      <Text variant="meta">{t("issuedBy")}</Text>
    </Stack>
  );
}

type T = Awaited<ReturnType<typeof getTranslations<"share">>>;


function Lines({ lines, currency, en, both, t }: { lines: SharedLine[]; currency: Currency; en: boolean; both: boolean; t: T }) {
  const name = (ar: string, eng: string | null | undefined) => (both && eng && eng !== ar ? `${ar} / ${eng}` : en && eng ? eng : ar);
  const anyDiscount = lines.some((l) => Number(l.discount) !== 0);
  const anyTax = lines.some((l) => Number(l.tax_amount) !== 0);
  const columns: Column<SharedLine>[] = [
    {
      key: "item", header: t("item"), kind: "name", rowHeader: true,
      cell: (l) => <bdi>{name(l.item_name_ar, l.item_name_en)} — {name(l.unit_name_ar, l.unit_name_en)}</bdi>,
    },
    { key: "qty", header: t("qty"), kind: "num", cell: (l) => <bdi dir="ltr">{qty(l.qty)}</bdi> },
    { key: "price", header: t("price"), kind: "num", cell: (l) => <Amount value={qty(l.unit_price)} currency={currency} /> },
    { key: "discount", header: t("discount"), kind: "num", hidden: !anyDiscount, cell: (l) => <Amount value={money(l.discount, currency)} currency={currency} /> },
    { key: "tax", header: t("tax"), kind: "num", hidden: !anyTax, cell: (l) => <Amount value={money(l.tax_amount, currency)} currency={currency} /> },
    { key: "total", header: t("lineTotal"), kind: "num", cell: (l) => <Amount value={money(l.line_total, currency)} currency={currency} /> },
  ];
  return <DataTable label={t("linesLabel")} rows={lines} rowKey={(l) => String(l.line_no)} columns={columns} />;
}

/** The receipt's part left on the account; null when the server did not say (an older answer). */
function onAccountOf(doc: Extract<SharedDocument, { type: "customer_receipt" }>): number | null {
  return typeof doc.on_account === "number" ? doc.on_account : null;
}

function totals(doc: Exclude<SharedDocument, { type: "customer_receipt" } | SharedPurchaseOrder | SharedPayslip | SharedStatement>, t: T) {
  const d = doc.document;
  const cur = d.currency;
  const row = (term: string, v: number, large = false) => ({ term, value: <Amount value={money(v, cur)} currency={cur} large={large} /> });
  const items = [row(t("subtotal"), d.subtotal)];
  if (Number(d.discount_total) !== 0) items.push(row(t("discount"), d.discount_total));
  if (Number(d.tax_total) !== 0) items.push(row(t("tax"), d.tax_total));
  items.push(row(t("total"), d.total, true));
  if (doc.type === "sales_invoice") {
    items.push(row(t("paid"), doc.document.paid_amount));
    if (Number(doc.document.change_amount) !== 0) items.push({ term: t("change"), value: <Amount value={money(doc.document.change_amount, "SDG")} currency="SDG" /> });
    // collected after the sale = the credit part minus what is still owed, so paid + collected + remaining add up to the total (review m-3)
    const collected = (parseUnits(String(doc.document.balance_due), 2) ?? BigInt(0)) - (parseUnits(String(doc.document.open_amount), 2) ?? BigInt(0));
    if (doc.document.status !== "cancelled" && collected > BigInt(0)) items.push({ term: t("collected"), value: <Amount value={formatMoney(unitsToFixed(collected, 2), cur, { audience: "merchant" }).split(" ")[0]} currency={cur} /> });
    // what is still owed now (wave 1: balance_due minus the receipts), never the credit part frozen at the sale (E4-C2)
    items.push(row(t("balanceDue"), doc.document.open_amount));
  } else if (doc.type === "sales_return") {
    if (Number(doc.document.cash_refund) !== 0) items.push(row(t("cashRefund"), doc.document.cash_refund));
    if (Number(doc.document.balance_credit) !== 0) items.push(row(t("balanceCredit"), doc.document.balance_credit));
  }
  return items;
}
