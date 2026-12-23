import { createTranslator } from "next-intl";
import { getLocale, getTranslations } from "next-intl/server";
import arMessages from "@/i18n/ar.json";
import enMessages from "@/i18n/en.json";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintDocument, PrintTable } from "@/components/ui/PrintDocument";
import type { PrintParty, PrintStatus, PrintTerm } from "@/components/ui/PrintDocument";
import { Text } from "@/components/ui/text";
import { letterheadFrom } from "@/components/print-letterhead";
import type { SharedPurchaseOrder } from "@/types/share";
import { partySnapshot } from "@/types/party";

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
 * A purchase order behind a share link (PRD 05 §3, P25; migration 20270120000003 G): what to send and when, no price of any kind (the
 * supplier prices it on his invoice; the server never returns a cost here). Printable on A4 and on a phone. A closed or cancelled order
 * says so first: the supplier learns the rest is no longer expected.
 */
export async function SharedOrderView({ doc, both = false }: { doc: SharedPurchaseOrder; both?: boolean }) {
  const [tHere, tpHere, locale] = await Promise.all([getTranslations("share"), getTranslations("printDoc"), getLocale()]);
  const tAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "share" });
  const tEn = createTranslator({ locale: "en", messages: enMessages, namespace: "share" });
  const t = (both ? (k: Parameters<typeof tAr>[0]) => `${tAr(k)} · ${tEn(k)}` : tHere) as typeof tHere;
  const tpAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "printDoc" });
  const tpEn = createTranslator({ locale: "en", messages: enMessages, namespace: "printDoc" });
  const tp = (both ? (k: Parameters<typeof tpAr>[0]) => `${tpAr(k)} · ${tpEn(k)}` : tpHere) as typeof tpHere;
  const en = locale === "en";
  const d = doc.document;
  const name = (ar: string, eng: string | null) => (both && eng && eng !== ar ? `${ar} / ${eng}` : en && eng ? eng : ar);
  // M3 / T7-A1: the buyer (this company) as the order was issued, and the branch that orders
  const letterhead = await letterheadFrom(doc.company, null, { branch: doc.branch, both });
  const meta: PrintTerm[] = [{ term: t("date"), value: <bdi dir="ltr">{date(d.date)}</bdi> }];
  if (d.expected_date) meta.push({ term: t("expectedDate"), value: <bdi dir="ltr">{date(d.expected_date)}</bdi> });
  // M7: the supplier's tax number and registration, when sent and set (since T7-A3 the server sends the supplier's name only: nothing shows)
  const supplier = partySnapshot(doc.supplier);
  const parties: PrintParty[] = doc.supplier ? [{
    label: t("supplier"),
    name: <bdi>{doc.supplier.name}</bdi>,
    lines: [
      ...(supplier?.taxNumber ? [<>{t("supplierTaxNumber")}: <bdi dir="ltr">{supplier.taxNumber}</bdi></>] : []),
      ...(supplier?.commercialRegistration ? [<>{t("supplierCommercialRegistration")}: <bdi dir="ltr">{supplier.commercialRegistration}</bdi></>] : []),
    ],
  }] : [];
  const stopped = d.status === "closed" || d.status === "cancelled";
  const status: PrintStatus | undefined = d.status === "closed" || d.status === "cancelled" ? { label: t(`orderStatus.${d.status}`), tone: "void" }
    : d.status === "draft" ? { label: tp("status.draft"), tone: "draft" } : undefined;

  return (
    <Stack gap="lg">
      <NoPrint><Actions><PrintAction label={t("print")} paper="a4" running={status ? `${status.label} · ${d.number}` : d.number} /></Actions></NoPrint>
      <PrintDocument
        screen
        {...letterhead}
        title={t("kind.purchase_order")}
        number={d.number}
        meta={meta}
        status={status}
        notice={stopped ? <>{t(`orderStatus.${d.status}`)} — {t("orderStoppedNotice")}</> : null}
        parties={parties}
        notes={[
          ...(d.notes ? [{ label: t("notes"), value: <bdi>{d.notes}</bdi> }] : []),
          { label: "", value: <Text variant="meta">{t("orderPriceNote")}</Text> },
        ]}
        signatures={[tp("sign.preparedBy"), tp("sign.approvedBy"), tp("sign.supplier")]}
        footer={t("issuedBy")}
      >
        {(close) => (
          <PrintTable close={close} label={t("linesLabel")} rows={doc.lines} rowKey={(l) => String(l.line_no)} numbered columns={[
            { key: "item", header: t("item"), cell: (l) => <bdi>{name(l.item_name_ar, l.item_name_en)} — {name(l.unit_name_ar, l.unit_name_en)}</bdi> },
            { key: "qty", header: t("qty"), num: true, cell: (l) => <bdi dir="ltr" data-testid={`shared-qty-${l.line_no}`}>{qty(l.qty)}</bdi> },
          ]} />
        )}
      </PrintDocument>
    </Stack>
  );
}
