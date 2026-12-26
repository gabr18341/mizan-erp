import type { ReactNode } from "react";
import { createTranslator } from "next-intl";
import { getLocale, getTranslations } from "next-intl/server";
import arMessages from "@/i18n/ar.json";
import enMessages from "@/i18n/en.json";
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import { Text } from "@/components/ui/text";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintAmount, PrintDocument, PrintFacts, PrintHeading, PrintLines, PrintTable } from "@/components/ui/PrintDocument";
import type { PrintBox, PrintColumn, PrintStatus, PrintTerm, PrintTotal } from "@/components/ui/PrintDocument";
import { amountWords, letterheadFrom, partyRows } from "@/components/print-letterhead";
import { moneyOn, paperCurrency } from "@/lib/print/money";
import type { PaperMoney } from "@/lib/print/money";
import type { Currency, SharedDocument, SharedLine, SharedPayslip, SharedPurchaseOrder, SharedStatement } from "@/types/share";
import { SharedOrderView } from "@/features/purchases/components/SharedOrderView";
import { SharedPayslipView } from "@/features/hr/components/SharedPayslipView";
import { SharedStatementView } from "./SharedStatementView";
import { paperName, partySnapshot } from "@/types/party";
import { bankTerms } from "@/lib/print/bank";

// JSON numbers of numeric columns, formatted through their string form (no float arithmetic anywhere on this page)
// a line's figure carries no currency: the document says it in its head and on every total
const money = (v: number, currency: Currency) => moneyOn(true)(v, currency).split(" ")[0];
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
 * One document, read-only and printable (PRD 04 §6), on the unified print document (PrintDocument, shown on screen as the sheet itself):
 * the seller as the document was issued, the customer, the lines, the totals and the amount in words. Server-rendered: only the print
 * button runs in the browser. Two pages draw it, so their papers are one paper: the public share link (what public_document_view returns
 * and nothing else: no id, no cost and, by the owner's decision, no logo) and the print page inside the app (/[companyId]/print:
 * document_view, the same answer for a signed-in member), which hands it the company's `logo`.
 */
export async function SharedDocumentView({ doc: shared, both = false, logo = null }: {
  doc: SharedDocument; both?: boolean;
  /** the company's signed logo, inside the app only; a statement has none here (its in-app paper is the statement page's own) */
  logo?: string | null;
}) {
  // a purchase order goes to a supplier: no prices, no totals (T005 Task 11, carry 3)
  if (shared.type === "purchase_order") return <SharedOrderView doc={shared} both={both} logo={logo} />;
  // a statement is a frozen copy of one customer's account (T7-C)
  if (shared.type === "customer_statement") return <SharedStatementView doc={shared} both={both} />;
  // a payslip goes to one employee: his pay only (T005 Task 12, carry 5)
  if (shared.type === "payslip") return <SharedPayslipView doc={shared} both={both} logo={logo} />;
  const doc = shared;
  const [tHere, tpHere, locale] = await Promise.all([getTranslations("share"), getTranslations("printDoc"), getLocale()]);
  // the request loads only its own language's messages, so the two catalogs are read directly here
  const tAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "share" });
  const tEn = createTranslator({ locale: "en", messages: enMessages, namespace: "share" });
  const en = locale === "en";
  const pm = moneyOn(en && !both);
  // «عربي + English» (?lang=both): every label in both languages, item names too when the item has an English name
  const t = (both ? (k: Parameters<typeof tAr>[0]) => `${tAr(k)} · ${tEn(k)}` : tHere) as T;
  const tpAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "printDoc" });
  const tpEn = createTranslator({ locale: "en", messages: enMessages, namespace: "printDoc" });
  const tp = (both ? (k: Parameters<typeof tpAr>[0]) => `${tpAr(k)} · ${tpEn(k)}` : tpHere) as typeof tpHere;
  const d = doc.document;
  const cur = d.currency;
  const cancelled = d.status === "cancelled";
  // a quote runs out only while it could still be accepted (the quotes list's rule, sales/repository.ts quoteRow): a rejected one is rejected,
  // a converted one is an invoice now. A draft has no mark: a quote binds no account and printing it is a way of sending it (owner's rule)
  const quote = doc.type === "sales_quote" ? doc.document : null;
  const expired = quote !== null && quote.expired && (quote.status === "draft" || quote.status === "sent" || quote.status === "accepted");
  const rejected = quote?.status === "rejected";
  // M3 / T7-A1: the seller as the document was issued, and the issuing branch
  const letterhead = await letterheadFrom(doc.company, logo, { branch: doc.branch, both });

  const meta: PrintTerm[] = [{ term: t("date"), value: <bdi dir="ltr">{date(d.date)}</bdi> }];
  if (doc.type === "sales_invoice" && doc.document.due_date) meta.push({ term: t("dueDate"), value: <bdi dir="ltr">{date(doc.document.due_date)}</bdi> });
  // a quote: until when its prices hold (the company's calendar, judged on the server: Review Focus 1)
  if (doc.type === "sales_quote" && doc.document.valid_until) meta.push({ term: t("validUntil"), value: <bdi dir="ltr">{date(doc.document.valid_until)}</bdi> });
  if (doc.type === "sales_return" && doc.document.original_number) meta.push({ term: t("originalInvoice"), value: <bdi dir="ltr">{doc.document.original_number}</bdi> });
  // T009: the number of the customer's own purchase order, on an invoice and a quote that have one
  if ((doc.type === "sales_invoice" || doc.type === "sales_quote") && doc.document.customer_po_number) meta.push({ term: t("customerPo"), value: <bdi>{doc.document.customer_po_number}</bdi> });
  // the figures of the lines carry no code, so the document says its currency once here (and on every total)
  meta.push({ term: tp("currency"), value: <bdi dir="ltr">{paperCurrency(cur, en && !both)}</bdi> });

  // M7: the buyer's tax number and registration as the document was issued, when sent and set (T7-A3b: a sales invoice only, any customer type); T8-4: his
  // phone and address on an invoice and a quote, a row only for what is written
  const buyer = partySnapshot(doc.customer);
  const party: PrintBox = { title: tp("box.customer"), rows: doc.customer ? partyRows(t("customer"), { ...buyer, name: paperName(doc.customer.name, doc.customer.name_en, { en, both }), phone: doc.customer.phone, address: doc.customer.address },
    { ...letterhead.labels, taxNumber: t("customerTaxNumber"), commercialRegistration: t("customerCommercialRegistration") }) : [] };
  // how he paid, beside who he is
  if (doc.type === "customer_receipt") {
    party.rows.push({ term: t("method"), value: t(`methods.${doc.document.method}`) });
    if (doc.document.reference) party.rows.push({ term: t("reference"), value: <bdi>{doc.document.reference}</bdi> });
  }
  const box = { sales_invoice: "box.invoice", sales_quote: "box.quote", sales_return: "box.salesReturn", customer_receipt: "box.receipt" } as const;

  const notice = cancelled ? <>{t("cancelled")} — {t("cancelledNotice")}</> : expired ? <>{t("expired")} — {t("expiredNotice")}</> : rejected ? tp("rejectedNotice") : null;
  const total = doc.type === "customer_receipt" ? doc.document.amount : doc.document.total;
  const words = await amountWords(total, cur, { both });
  const status: PrintStatus | undefined = cancelled ? { label: t("cancelled"), tone: "void" } : expired ? { label: t("expired"), tone: "void" }
    : rejected ? { label: tp("status.rejected"), tone: "void" } : undefined;
  const notes: { label: ReactNode; value: ReactNode }[] = "notes" in d && d.notes ? [{ label: t("notes"), value: <bdi>{d.notes}</bdi> }] : [];
  // T009: the company's accounts to pay into, then its footer (terms, the return policy), under an invoice and a quote
  if (doc.type === "sales_invoice" || doc.type === "sales_quote") {
    for (const [i, a] of (doc.bank_accounts ?? []).entries()) {
      notes.push({ label: i === 0 ? tp("bankAccounts") : "", value: <PrintFacts items={bankTerms(a, { bank: tp("bank.name"), holder: tp("bank.holder"), number: tp("bank.number"), iban: tp("bank.iban") })
        .map((r) => ({ term: r.term, value: <bdi dir={r.ltr ? "ltr" : undefined}>{r.value}</bdi> }))} /> });
    }
    if (doc.invoice_footer) notes.push({ label: tp("terms"), value: <PrintLines text={doc.invoice_footer} /> });
  }
  const signatures = doc.type === "sales_invoice" ? [tp("sign.receiver"), tp("sign.seller")]
    : doc.type === "sales_return" ? [tp("sign.receiver"), tp("sign.accountant")]
    : doc.type === "customer_receipt" ? [tp("sign.cashier"), tp("sign.payer")] : [];

  return (
    <Stack gap="lg">
      <NoPrint><Actions><PrintAction label={t("print")} paper="a4" running={status ? `${status.label} · ${d.number}` : d.number} /></Actions></NoPrint>
      <PrintDocument
        screen
        {...letterhead}
        title={t(doc.type === "sales_return" && doc.document.undelivered ? "kind.sales_return_undelivered" : `kind.${doc.type}`)}
        number={d.number}
        data={{ title: tp(doc.type === "sales_return" && doc.document.undelivered ? "box.creditNote" : box[doc.type]), rows: meta }}
        party={party}
        status={status}
        notice={notice}
        totals={doc.type === "customer_receipt" ? [] : totals(doc, t, pm)}
        words={words}
        notes={notes}
        signatures={signatures}
        footer={t("issuedBy")}
        // a quote has no payments
        after={(doc.type === "sales_invoice" || doc.type === "sales_return") && doc.payments.length > 0 ? (
          <>
            <PrintHeading>{t("paymentsLabel")}</PrintHeading>
            <PrintTable
              label={t("paymentsLabel")}
              rows={doc.payments.map((p, n) => ({ ...p, n }))}
              rowKey={(p) => String(p.n)}
              columns={[
                { key: "method", header: t("method"), cell: (p) => t(`methods.${p.method}`) },
                // a pound invoice may be paid in dollars: each payment names its own currency
                { key: "amount", header: t("amount"), num: true, cell: (p) => <bdi dir="ltr">{pm(p.amount, p.currency)}</bdi> },
              ]}
            />
          </>
        ) : null}
      >
        {(close) => (doc.type === "customer_receipt" ? <><ReceiptBody doc={doc} t={t} pm={pm} />{close}</> : <Lines lines={doc.lines} currency={cur} en={en} both={both} t={t} close={close} />)}
      </PrintDocument>
    </Stack>
  );
}

/** A receipt's body: the amount in its box, then what it settled (invoices, earlier debts) and what is left on the account. */
function ReceiptBody({ doc, t, pm }: { doc: Extract<SharedDocument, { type: "customer_receipt" }>; t: T; pm: PaperMoney }) {
  const cur = doc.document.currency;
  return (
    <>
      <PrintAmount value={<bdi dir="ltr">{pm(doc.document.amount, cur)}</bdi>} />
      {doc.allocations.length > 0 ? (
        <>
          <PrintHeading>{t("allocationsLabel")}</PrintHeading>
          <PrintTable
            label={t("allocationsLabel")}
            rows={doc.allocations}
            rowKey={(a) => a.number}
            columns={[
              { key: "number", header: t("invoice"), cell: (a) => <bdi dir="ltr">{a.number}</bdi> },
              { key: "amount", header: t("amount"), num: true, cell: (a) => <bdi dir="ltr">{pm(a.amount, a.currency)}</bdi> },
            ]}
          />
        </>
      ) : null}
      {/* the earlier debts it settled by name (an opening balance, an older debt): never called a credit on the account (N6) */}
      {(doc.debit_allocations?.length ?? 0) > 0 ? (
        <>
          <PrintHeading>{t("debtsLabel")}</PrintHeading>
          <PrintTable
            label={t("debtsLabel")}
            rows={(doc.debit_allocations ?? []).map((a, i) => ({ ...a, key: String(i) }))}
            rowKey={(a) => a.key}
            columns={[
              { key: "kind", header: t("debt"), cell: (a) => <>{t(`debtKind.${a.kind}`)}{a.reference ? <> · <bdi>{a.reference}</bdi></> : null}</> },
              { key: "date", header: t("date"), cell: (a) => <bdi dir="ltr">{date(a.date)}</bdi> },
              { key: "amount", header: t("amount"), num: true, cell: (a) => <bdi dir="ltr">{pm(a.amount, a.currency)}</bdi> },
            ]}
          />
        </>
      ) : null}
      {onAccountOf(doc) !== null && Number(onAccountOf(doc)) > 0 ? (
        <Text>{t("onAccountLeft")}: <bdi dir="ltr">{pm(Number(onAccountOf(doc)), cur)}</bdi></Text>
      ) : doc.allocations.length === 0 && (doc.debit_allocations?.length ?? 0) === 0 && onAccountOf(doc) === null ? (
        // an older server sends neither: what the receipt settled is not known here
        <Text variant="meta">{t("onAccount")}</Text>
      ) : null}
    </>
  );
}

type T = Awaited<ReturnType<typeof getTranslations<"share">>>;

function Lines({ lines, currency, en, both, t, close }: { lines: SharedLine[]; currency: Currency; en: boolean; both: boolean; t: T; close: ReactNode }) {
  const name = (ar: string, eng: string | null | undefined) => (both && eng && eng !== ar ? `${ar} / ${eng}` : en && eng ? eng : ar);
  const anyDiscount = lines.some((l) => Number(l.discount) !== 0);
  const anyTax = lines.some((l) => Number(l.tax_amount) !== 0);
  const columns: PrintColumn<SharedLine>[] = [
    { key: "item", header: t("item"), cell: (l) => <bdi>{name(l.item_name_ar, l.item_name_en)} — {name(l.unit_name_ar, l.unit_name_en)}</bdi> },
    { key: "qty", header: t("qty"), num: true, cell: (l) => <bdi dir="ltr">{qty(l.qty)}</bdi> },
    { key: "price", header: t("price"), num: true, cell: (l) => <bdi dir="ltr">{qty(l.unit_price)}</bdi> },
    { key: "discount", header: t("discount"), num: true, hidden: !anyDiscount, cell: (l) => <bdi dir="ltr">{money(l.discount, currency)}</bdi> },
    { key: "tax", header: t("tax"), num: true, hidden: !anyTax, cell: (l) => <bdi dir="ltr">{money(l.tax_amount, currency)}</bdi> },
    { key: "total", header: t("lineTotal"), num: true, cell: (l) => <bdi dir="ltr">{money(l.line_total, currency)}</bdi> },
  ];
  return <PrintTable label={t("linesLabel")} rows={lines} rowKey={(l) => String(l.line_no)} columns={columns} numbered close={close} />;
}

/** The receipt's part left on the account; null when the server did not say (an older answer). */
function onAccountOf(doc: Extract<SharedDocument, { type: "customer_receipt" }>): number | null {
  return typeof doc.on_account === "number" ? doc.on_account : null;
}

function totals(doc: Exclude<SharedDocument, { type: "customer_receipt" } | SharedPurchaseOrder | SharedPayslip | SharedStatement>, t: T, pm: PaperMoney) {
  const d = doc.document;
  const cur = d.currency;
  const row = (term: string, v: number, grand = false): PrintTotal => ({ term, value: <bdi dir="ltr">{pm(v, cur)}</bdi>, grand });
  const items: PrintTotal[] = [row(t("subtotal"), d.subtotal)];
  if (Number(d.discount_total) !== 0) items.push(row(t("discount"), d.discount_total));
  if (Number(d.tax_total) !== 0) items.push(row(t("tax"), d.tax_total));
  items.push(row(t("total"), d.total, true));
  if (doc.type === "sales_invoice") {
    items.push(row(t("paid"), doc.document.paid_amount));
    if (Number(doc.document.change_amount) !== 0) items.push({ term: t("change"), value: <bdi dir="ltr">{pm(doc.document.change_amount, "SDG")}</bdi> });
    // collected after the sale = the credit part minus what is still owed, so paid + collected + remaining add up to the total (review m-3)
    const collected = (parseUnits(String(doc.document.balance_due), 2) ?? BigInt(0)) - (parseUnits(String(doc.document.open_amount), 2) ?? BigInt(0));
    if (doc.document.status !== "cancelled" && collected > BigInt(0)) items.push({ term: t("collected"), value: <bdi dir="ltr">{pm(unitsToFixed(collected, 2), cur)}</bdi> });
    // what is still owed now (wave 1: balance_due minus the receipts), never the credit part frozen at the sale (E4-C2)
    items.push(row(t("balanceDue"), doc.document.open_amount));
  } else if (doc.type === "sales_return") {
    if (Number(doc.document.cash_refund) !== 0) items.push(row(t("cashRefund"), doc.document.cash_refund));
    if (Number(doc.document.balance_credit) !== 0) items.push(row(t("balanceCredit"), doc.document.balance_credit));
  }
  return items;
}
