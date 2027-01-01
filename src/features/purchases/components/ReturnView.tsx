import { getLocale, getTranslations } from "next-intl/server";
import { moneyOn, paperCurrency } from "@/lib/print/money";
import { Alert } from "@/components/ui/Alert";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { Link } from "@/components/ui/Link";
import { NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintDocument, PrintTable } from "@/components/ui/PrintDocument";
import { amountWords, partyRows } from "@/components/print-letterhead";
import type { Letterhead } from "@/components/print-letterhead";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { ReturnDetail } from "@/types/purchases";
import { returnLineShown } from "../purchase-model";
import { day, money, qty } from "./format";
import { PartyIdentityHint } from "@/components/PartyIdentityHint";
import { hasPartyIdentity } from "@/types/party";
import { hrefWithBranch } from "@/lib/branch/current-branch";

/**
 * One purchase return or credit note. A goods line taken after a price credit keeps its original price while its amount was netted
 * (20270120000005 D2): the line shows its own amount, never qty x price, and says why (carry 5).
 */
export async function ReturnView({ companyId, branch, doc, letterhead }: {
  /** the shell's current branch, kept by the links (R42) */
  branch: string | null;
  companyId: string; doc: ReturnDetail;
  /** unified printing: the company's letterhead (identity and logo) on the printed return */
  letterhead: Letterhead;
}) {
  const [t, ti, tp, locale] = await Promise.all([getTranslations("purchases.returns"), getTranslations("purchases.invoice"), getTranslations("printDoc"), getLocale()]);
  const en = locale === "en";
  const pm = moneyOn(en);
  const cur = doc.currency;
  // a claim's credit note that holds freight says both parts, in its own currency alone: this page is printed for the supplier
  const parts = doc.freightAmount ? [{ term: t("goodsValue"), amount: doc.subtotal - doc.freightAmount }, { term: t("freightValue"), amount: doc.freightAmount }].map((p) => ({ ...p, amount: p.amount.toFixed(2) })) : [];
  const words = await amountWords(doc.total, cur);
  const shown = doc.lines.map((l) => ({ ...l, shown: returnLineShown({ qty: l.qty, unit_cost: l.unitCost, line_total: l.lineTotal, tax_amount: l.taxAmount }) }));
  return (
    <Stack gap="lg">
      <NoPrint>
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("titleOf", { kind: t(`kindName.${doc.kind}`), number: doc.number })}
        actions={<><StatusBadge tone={doc.cancelled ? "cancelled" : "posted"}>{t(doc.cancelled ? "cancelled" : "posted")}</StatusBadge><PrintAction label={t("print")} paper="a4" scope="document" running={doc.cancelled ? `${t("cancelled")} · ${doc.number}` : doc.number} /></>} />
      {doc.claim && doc.cancelled ? <Alert tone="warning">{t("claimCreditCancelled")}</Alert> : null}
      <FactGrid columns={3} items={[
        { label: t("supplier"), icon: "user", value: <Link href={hrefWithBranch(`/${companyId}/purchases/suppliers/${doc.supplierId}`, branch)}><bdi>{doc.supplierName}</bdi></Link>,
          hint: hasPartyIdentity(doc.partyIdentity) ? <PartyIdentityHint identity={doc.partyIdentity} /> : undefined },
        { label: t("date"), icon: "calendar", value: <bdi dir="ltr">{day(doc.returnDate)}</bdi> },
        { label: t("invoice"), icon: "receipt", value: doc.originalInvoiceId ? <Link href={hrefWithBranch(`/${companyId}/purchases/invoices/${doc.originalInvoiceId}`, branch)}><bdi dir="ltr">{doc.originalNumber ?? ""}</bdi></Link> : "—" },
        ...(doc.claim ? [{ label: t("claim"), icon: "clipboard" as const, value: <Link href={hrefWithBranch(`/${companyId}/purchases/claims/${doc.claim.id}`, branch)}><bdi dir="ltr">{doc.claim.number}</bdi></Link> }] : []),
        ...parts.map((p) => ({ label: p.term, icon: "info" as const, value: <bdi dir="ltr">{money(p.amount, cur)}</bdi> })),
        { label: t("total"), icon: "wallet", value: <bdi dir="ltr" data-testid="return-total">{money(doc.total, cur)}</bdi> },
        ...(doc.warehouseName ? [{ label: t("warehouse"), icon: "warehouse" as const, value: <bdi>{doc.warehouseName}</bdi> }] : []),
        ...(doc.supplierRef ? [{ label: t("supplierRef"), icon: "info" as const, value: <bdi dir="ltr">{doc.supplierRef}</bdi> }] : []),
      ]} />
      {doc.lines.length > 0 ? (
        <Stack>
          <Heading>{t("lines")}</Heading>
          <DataTable label={t("lines")} rows={shown} rowKey={(l) => String(l.lineNo)} columns={[
            { key: "item", header: t("item"), kind: "name", cell: (l) => <><bdi>{l.itemName}</bdi>{l.batchNo ? <Text variant="meta">{t("batch", { batch: l.batchNo })}</Text> : null}</> },
            { key: "qty", header: t("qty"), kind: "num", cell: (l) => <bdi dir="ltr">{`${qty(l.qty)} ${l.unitName}`}</bdi> },
            { key: "price", header: t("price"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.unitCost, cur)}</bdi> },
            { key: "amount", header: t("lineAmount"), kind: "num", cellTestId: (l) => `rline-amount-${l.lineNo}`, cell: (l) => <bdi dir="ltr">{money(l.shown.amount, cur)}</bdi> },
          ]} />
          {shown.some((l) => l.shown.netted) ? <Text variant="meta">{t("nettedNote")}</Text> : null}
        </Stack>
      ) : <Text>{doc.claim ? t("claimCreditOf", { number: doc.claim.number }) : t("creditOnly")}</Text>}
      {doc.notes ? <Text variant="meta">{doc.notes}</Text> : null}
      {doc.cancelled ? null : <Text variant="meta">{t(doc.claim ? "claimCreditUndo" : "noUndo")}</Text>}
    </Stack>
      </NoPrint>
      {/* unified printing: the return (or credit note) as the supplier receives it on paper */}
      <PrintDocument
        {...letterhead}
        title={doc.kind === "goods" ? tp("kind.purchaseReturn") : t("kindName.price_credit")}
        notice={doc.claim && doc.cancelled ? t("claimCreditCancelled") : null}
        number={doc.number}
        data={{ title: tp("box.salesReturn"), rows: [
          { term: t("date"), value: <bdi dir="ltr">{day(doc.returnDate)}</bdi> },
          ...(doc.originalInvoiceId ? [{ term: t("invoice"), value: doc.originalNumber ? <bdi dir="ltr">{doc.originalNumber}</bdi> : tp("hiddenNumber") }] : []),
          ...(doc.supplierRef ? [{ term: t("supplierRef"), value: <bdi dir="ltr">{doc.supplierRef}</bdi> }] : []),
          { term: tp("currency"), value: <bdi dir="ltr">{paperCurrency(cur, en)}</bdi> },
          ...(doc.warehouseName ? [{ term: t("warehouse"), value: <bdi>{doc.warehouseName}</bdi> }] : []),
        ] }}
        party={{ title: tp("box.supplier"), rows: partyRows(t("supplier"), { ...doc.partyIdentity, name: doc.supplierName }, letterhead.labels) }}
        status={doc.cancelled ? { label: t("cancelled"), tone: "void" } : { label: t("posted"), tone: "ok" }}
        totals={[
          ...(doc.subtotal !== doc.total ? [{ term: ti("subtotal"), value: <bdi dir="ltr">{pm(doc.subtotal, cur)}</bdi> }] : []),
          ...parts.map((p) => ({ term: p.term, value: <bdi dir="ltr">{pm(p.amount, cur)}</bdi> })),
          ...(doc.discountTotal ? [{ term: ti("discountTotal"), value: <bdi dir="ltr">{pm(doc.discountTotal, cur)}</bdi> }] : []),
          ...(doc.taxTotal ? [{ term: t("tax"), value: <bdi dir="ltr">{pm(doc.taxTotal, cur)}</bdi> }] : []),
          { term: t("total"), value: <bdi dir="ltr">{pm(doc.total, cur)}</bdi>, grand: true },
        ]}
        words={words}
        notes={[
          ...(doc.notes ? [{ label: tp("reason"), value: <bdi>{doc.notes}</bdi> }] : []),
          ...(shown.some((l) => l.shown.netted) ? [{ label: tp("notes"), value: t("nettedNote") }] : []),
        ]}
        signatures={[tp("sign.deliverer"), tp("sign.supplier")]}
        footer={letterhead.footer}
      >
        {(close) => (doc.lines.length > 0 ? (
          <PrintTable close={close} label={t("lines")} rows={shown} rowKey={(l) => String(l.lineNo)} numbered columns={[
            { key: "item", header: t("item"), cell: (l) => <><bdi>{l.itemName}</bdi>{l.batchNo ? <> · {t("batch", { batch: l.batchNo })}</> : null}</> },
            { key: "qty", header: t("qty"), num: true, cell: (l) => <bdi dir="ltr">{`${qty(l.qty)} ${l.unitName}`}</bdi> },
            { key: "price", header: t("price"), num: true, cell: (l) => <bdi dir="ltr">{pm(l.unitCost, cur)}</bdi> },
            { key: "tax", header: t("tax"), num: true, hidden: shown.every((l) => !l.taxAmount), cell: (l) => <bdi dir="ltr">{pm(l.taxAmount, cur)}</bdi> },
            { key: "amount", header: t("lineAmount"), num: true, cell: (l) => <bdi dir="ltr">{pm(l.shown.amount, cur)}</bdi> },
          ]} />
        ) : <>{doc.claim ? t("claimCreditOf", { number: doc.claim.number }) : t("creditOnly")}{close}</>)}
      </PrintDocument>
    </Stack>
  );
}
