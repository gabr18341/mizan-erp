import { createTranslator } from "next-intl";
import { getLocale, getTranslations } from "next-intl/server";
import arMessages from "@/i18n/ar.json";
import enMessages from "@/i18n/en.json";
import type { ReactNode } from "react";
import { Alert } from "@/components/ui/Alert";
import { DataTable } from "@/components/ui/DataTable";
import { DescriptionList } from "@/components/ui/List";
import { NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { PageHeader, Text } from "@/components/ui/text";
import type { SharedPurchaseOrder } from "@/types/share";
import { SharedCompanyIdentity } from "@/features/sales/components/SharedCompanyIdentity";
import { sharedCompanyLines } from "@/features/sales/components/shared-company";
import { partySnapshot } from "@/types/party";

const DOCUMENT_PAGE_CSS = "size: A4 portrait; margin: 14mm;";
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
  const [tHere, locale] = await Promise.all([getTranslations("share"), getLocale()]);
  const tAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "share" });
  const tEn = createTranslator({ locale: "en", messages: enMessages, namespace: "share" });
  const t = (both ? (k: Parameters<typeof tAr>[0]) => `${tAr(k)} · ${tEn(k)}` : tHere) as typeof tHere;
  const en = locale === "en";
  const d = doc.document;
  const name = (ar: string, eng: string | null) => (both && eng && eng !== ar ? `${ar} / ${eng}` : en && eng ? eng : ar);
  const branchName = doc.branch ? (en && doc.branch.name_en ? doc.branch.name_en : doc.branch.name_ar) : null;
  const branchLine = [branchName, doc.branch?.address, doc.branch?.phone].filter(Boolean).join(" · ");
  // M3: the company's legal name (else its name), tax number, commercial registration and contact, when set
  const seller = sharedCompanyLines(doc.company, { en, both });
  const facts: { term: string; value: ReactNode }[] = [{ term: t("date"), value: <bdi dir="ltr">{date(d.date)}</bdi> }];
  if (doc.supplier) facts.push({ term: t("supplier"), value: <bdi>{doc.supplier.name}</bdi> });
  // M7: the supplier's tax number and registration, when sent and set (since T7-A3 the server sends the supplier's name only: nothing shows)
  const supplier = partySnapshot(doc.supplier);
  if (supplier?.taxNumber) facts.push({ term: t("supplierTaxNumber"), value: <bdi dir="ltr">{supplier.taxNumber}</bdi> });
  if (supplier?.commercialRegistration) facts.push({ term: t("supplierCommercialRegistration"), value: <bdi dir="ltr">{supplier.commercialRegistration}</bdi> });
  if (d.expected_date) facts.push({ term: t("expectedDate"), value: <bdi dir="ltr">{date(d.expected_date)}</bdi> });
  const stopped = d.status === "closed" || d.status === "cancelled";

  return (
    <Stack gap="lg">
      <PageHeader eyebrow={<bdi>{seller.title}</bdi>} title={<>{t("kind.purchase_order")} <bdi dir="ltr">{d.number}</bdi></>}
        intro={branchLine ? <bdi>{branchLine}</bdi> : undefined}
        actions={<NoPrint><PrintAction label={t("print")} pageCss={DOCUMENT_PAGE_CSS} /></NoPrint>} />
      <SharedCompanyIdentity lines={seller} both={both} />
      {stopped ? (
        <Alert tone="warning"><StatusBadge tone="cancelled">{t(`orderStatus.${d.status}`)}</StatusBadge> {t("orderStoppedNotice")}</Alert>
      ) : null}
      <DescriptionList items={facts} />
      <DataTable label={t("linesLabel")} rows={doc.lines} rowKey={(l) => String(l.line_no)} columns={[
        { key: "item", header: t("item"), kind: "name", rowHeader: true, cell: (l) => <bdi>{name(l.item_name_ar, l.item_name_en)} — {name(l.unit_name_ar, l.unit_name_en)}</bdi> },
        { key: "qty", header: t("qty"), kind: "num", cell: (l) => <bdi dir="ltr" data-testid={`shared-qty-${l.line_no}`}>{qty(l.qty)}</bdi> },
      ]} />
      {d.notes ? <DescriptionList items={[{ term: t("notes"), value: <bdi>{d.notes}</bdi> }]} /> : null}
      <Text variant="meta">{t("orderPriceNote")}</Text>
      <Text variant="meta">{t("issuedBy")}</Text>
    </Stack>
  );
}
