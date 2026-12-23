import { getLocale, getTranslations } from "next-intl/server";
import { PrintAmount, PrintDocument, PrintFacts, PrintHeading, PrintTable } from "@/components/ui/PrintDocument";
import { amountWords, partyLines } from "@/components/print-letterhead";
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
  const settledDoc = (a: SupplierPaymentDetail["allocations"][number]) => (a.documentType === "purchase_invoice" ? (a.number ? <bdi dir="ltr">{a.number}</bdi> : tp("hiddenNumber")) : t("opening"));
  return (
    <PrintDocument
      {...letterhead}
      title={tp("kind.supplierPayment")}
      number={p.number ?? undefined}
      meta={[
        { term: t("date"), value: <bdi dir="ltr">{day(p.date)}</bdi> },
        ...(p.currency === "USD" && p.exchangeRate ? [{ term: tp("rate"), value: <bdi dir="ltr">{String(p.exchangeRate)}</bdi> }] : []),
      ]}
      notice={p.status === "cancelled" ? <>{ts("cancelled")}{p.cancelReason ? <> — <bdi>{p.cancelReason}</bdi></> : null}</> : null}
      status={{ label: ts(p.status), tone: p.status === "posted" ? "ok" : p.status === "draft" ? "draft" : "void" }}
      parties={[{ label: t("supplier"), name: <bdi>{p.supplierName}</bdi>, lines: partyLines(p.partyIdentity, letterhead.labels) }]}
      notes={p.notes ? [{ label: tp("notes"), value: <bdi>{p.notes}</bdi> }] : []}
      signatures={[tp("sign.cashier"), tp("sign.accountant"), tp("sign.receiver")]}
      footer={letterhead.footer}
    >
      <PrintAmount value={<bdi dir="ltr">{pm(p.amount, p.currency)}</bdi>} words={words.map((w) => `${w.label} ${w.value}`).join(" ")} />
      <PrintFacts items={[
        { term: t("box"), value: <bdi>{p.boxName}</bdi> },
        ...(p.reference ? [{ term: t("reference"), value: <bdi dir="ltr">{p.reference}</bdi> }] : []),
        ...(p.discount ? [{ term: t("discount"), value: <bdi dir="ltr">{pm(p.discount, p.currency)}</bdi> }] : []),
        // the supplier is in the party box and the settled documents in the table below: the facts name only what is not there
        ...(p.allocations.length === 0 ? [{ term: t("settled"), value: t("onAccount") }] : []),
      ]} />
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
