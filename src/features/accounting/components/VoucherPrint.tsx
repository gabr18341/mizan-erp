import { getLocale, getTranslations } from "next-intl/server";
import { PrintAmount, PrintDocument, PrintFacts } from "@/components/ui/PrintDocument";
import { amountWords, partyRows } from "@/components/print-letterhead";
import type { Letterhead } from "@/components/print-letterhead";
import { moneyOn } from "@/lib/print/money";
import type { VoucherDetail } from "@/types/accounting";
import { fmtDate } from "./format-lite";

const PAPER = {
  receipt: { kind: "cashReceipt", box: "payer", role: "receivedFrom", signs: ["cashier", "accountant", "payer"] },
  payment: { kind: "cashPayment", box: "payee", role: "paidTo", signs: ["cashier", "accountant", "receiver"] },
  expense: { kind: "expense", box: "payee", role: "paidTo", signs: ["cashier", "accountant", "receiver"] },
  transfer: { kind: "cashTransfer", box: "boxes", role: "paidTo", signs: ["cashier", "accountant", "receiver"] },
} as const;

/**
 * A receipt, a payment, an expense or a transfer that settles no customer's, supplier's or employee's account, on paper (T009): the amount in
 * figures and words, and in the party's box who was paid or who paid (vouchers.counterparty_name) and the box the money moved in. Without a
 * name the row is not there. `account` = the expense type or the counter account, by its name.
 */
export async function VoucherPrint({ voucher: v, account, letterhead }: { voucher: VoucherDetail; account: string; letterhead: Letterhead }) {
  const [t, tp, locale] = await Promise.all([getTranslations("accounting"), getTranslations("printDoc"), getLocale()]);
  const pm = moneyOn(locale === "en");
  const paper = PAPER[v.type];
  const words = await amountWords(v.amount, v.currency);
  const box = (term: string, name: string | null) => (name ? [{ term, value: <bdi>{name}</bdi> }] : []);
  return (
    <PrintDocument
      {...letterhead}
      title={tp(`kind.${paper.kind}`)}
      number={v.number ?? undefined}
      data={{ title: tp("box.voucher"), rows: [
        { term: t("vouchers.date"), value: <bdi dir="ltr">{fmtDate(v.voucherDate)}</bdi> },
        ...(v.currency === "USD" && v.exchangeRate ? [{ term: tp("rate"), value: <bdi dir="ltr">{String(v.exchangeRate)}</bdi> }] : []),
        ...(v.reference ? [{ term: t("vouchers.reference"), value: <bdi dir="ltr">{v.reference}</bdi> }] : []),
      ] }}
      party={{ title: tp(`box.${paper.box}`), rows: v.type === "transfer"
        ? [...box(t("vouchers.fromBox"), v.boxName), ...box(t("vouchers.toBox"), v.toBoxName)]
        : [...partyRows(tp(paper.role), { name: v.counterpartyName ?? "" }, letterhead.labels), ...box(tp("cashBox"), v.boxName)] }}
      notice={v.status === "cancelled" ? <>{t("status.cancelled")}{v.cancelReason ? <> — <bdi>{v.cancelReason}</bdi></> : null}</> : null}
      status={{ label: t(`status.${v.status}`), tone: v.status === "posted" ? "ok" : v.status === "draft" ? "draft" : "void" }}
      notes={v.notes ? [{ label: tp("notes"), value: <bdi>{v.notes}</bdi> }] : []}
      signatures={paper.signs.map((s) => tp(`sign.${s}`))}
      footer={letterhead.footer}
    >
      <PrintAmount value={<bdi dir="ltr">{pm(v.amount, v.currency)}</bdi>} words={words.map((w) => `${w.label} ${w.value}`).join(" ")} />
      {account ? <PrintFacts items={[{ term: tp(v.type === "expense" ? "expenseKind" : "forAccount"), value: <bdi>{account}</bdi> }]} /> : null}
    </PrintDocument>
  );
}
