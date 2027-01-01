import { getLocale, getTranslations } from "next-intl/server";
import { PrintAmount, PrintDocument, PrintFacts, PrintHeading, PrintTable } from "@/components/ui/PrintDocument";
import { amountWords, partyRows } from "@/components/print-letterhead";
import type { Letterhead } from "@/components/print-letterhead";
import type { SupplierPaymentDetail } from "@/types/purchases";
import { day } from "./format";
import { moneyOn } from "@/lib/print/money";

/**
 * A supplier payment on paper (unified printing): the payment voucher with the amount in figures and words, whom it was paid to, from which
 * box, its reference and what it settled, signed by the cashier, the accountant and the supplier who received it. Paper only: the payment's
 * page prints it alone (PrintAction scope "document").
 */
export async function PaymentPrint({ payment: p, letterhead }: { payment: SupplierPaymentDetail; letterhead: Letterhead }) {
  const [t, ts, tp, locale] = await Promise.all([getTranslations("purchases.payments"), getTranslations("purchases.status"), getTranslations("printDoc"), getLocale()]);
  const pm = moneyOn(locale === "en");
  const words = await amountWords(p.amount, p.currency);
  const settledDoc = (a: SupplierPaymentDetail["allocations"][number]) => (a.documentType === "purchase_invoice" ? (a.number ? <bdi dir="ltr">{a.number}</bdi> : tp("hiddenNumber"))
    : a.debt === "bill" && a.number ? <>{t("bill")} <bdi dir="ltr">{a.number}</bdi>{a.ref ? <> · <bdi dir="ltr">{a.ref}</bdi></> : null}</> : t(a.debt === "bill" ? "billHidden" : a.debt === null ? "debtHidden" : "opening"));
  const facts = [
    ...(p.discount ? [{ term: t("discount"), value: <bdi dir="ltr">{pm(p.discount, p.currency)}</bdi> }] : []),
    // the supplier and the box are in the head and the settled documents in the table below: the facts name only what is not there
    ...(p.allocations.length === 0 ? [{ term: t("settled"), value: t("onAccount") }] : []),
  ];
  return (
    <PrintDocument
      {...letterhead}
      title={tp("kind.supplierPayment")}
      number={p.number ?? undefined}
      data={{ title: tp("box.voucher"), rows: [
        { term: t("date"), value: <bdi dir="ltr">{day(p.date)}</bdi> },
        ...(p.currency === "USD" && p.exchangeRate ? [{ term: tp("rate"), value: <bdi dir="ltr">{String(p.exchangeRate)}</bdi> }] : []),
        ...(p.reference ? [{ term: t("reference"), value: <bdi dir="ltr">{p.reference}</bdi> }] : []),
      ] }}
      // whom it was paid to, and from which box
      party={{ title: tp("box.payee"), rows: [
        ...partyRows(t("supplier"), { ...p.partyIdentity, name: p.supplierName }, letterhead.labels),
        ...(p.boxName ? [{ term: tp("cashBox"), value: <bdi>{p.boxName}</bdi> }] : []),
      ] }}
      notice={p.status === "cancelled" ? <>{ts("cancelled")}{p.cancelReason ? <> — <bdi>{p.cancelReason}</bdi></> : null}</> : null}
      status={{ label: ts(p.status), tone: p.status === "posted" ? "ok" : p.status === "draft" ? "draft" : "void" }}
      notes={p.notes ? [{ label: tp("notes"), value: <bdi>{p.notes}</bdi> }] : []}
      signatures={[tp("sign.cashier"), tp("sign.accountant"), tp("sign.receiver")]}
      footer={letterhead.footer}
    >
      <PrintAmount value={<bdi dir="ltr">{pm(p.amount, p.currency)}</bdi>} words={words.map((w) => `${w.label} ${w.value}`).join(" ")} />
      {facts.length > 0 ? <PrintFacts items={facts} /> : null}
      {p.allocations.length > 0 ? (
        <>
          <PrintHeading>{t("settled")}</PrintHeading>
          <PrintTable label={t("settled")} rows={p.allocations} rowKey={(a) => `${a.documentType}:${a.documentId}`} numbered columns={[
            { key: "doc", header: t("document"), cell: settledDoc },
            { key: "amount", header: t("amount"), num: true, cell: (a) => <bdi dir="ltr">{pm(a.amount, p.currency)}</bdi> },
          ]} />
        </>
      ) : null}
    </PrintDocument>
  );
}
