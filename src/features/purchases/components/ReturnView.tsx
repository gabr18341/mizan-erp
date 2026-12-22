import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { Link } from "@/components/ui/Link";
import { NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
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
export async function ReturnView({ companyId, branch, doc, saved }: {
  /** the shell's current branch, kept by the links (R42) */
  branch: string | null;
  companyId: string; doc: ReturnDetail; saved: boolean }) {
  const t = await getTranslations("purchases.returns");
  const cur = doc.currency;
  const shown = doc.lines.map((l) => ({ ...l, shown: returnLineShown({ qty: l.qty, unit_cost: l.unitCost, line_total: l.lineTotal, tax_amount: l.taxAmount }) }));
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("titleOf", { kind: t(`kindName.${doc.kind}`), number: doc.number })}
        actions={<><StatusBadge tone="posted">{t("posted")}</StatusBadge><NoPrint><PrintAction label={t("print")} pageCss="size: A4 portrait; margin: 14mm;" /></NoPrint></>} />
      {saved ? <Alert tone="success"><span data-testid="return-saved">{t("saved", { number: doc.number })}</span></Alert> : null}
      <FactGrid columns={3} items={[
        { label: t("supplier"), icon: "user", value: <Link href={hrefWithBranch(`/${companyId}/purchases/suppliers/${doc.supplierId}`, branch)}><bdi>{doc.supplierName}</bdi></Link>,
          hint: hasPartyIdentity(doc.partyIdentity) ? <PartyIdentityHint identity={doc.partyIdentity} /> : undefined },
        { label: t("date"), icon: "calendar", value: <bdi dir="ltr">{day(doc.returnDate)}</bdi> },
        { label: t("invoice"), icon: "receipt", value: doc.originalInvoiceId ? <Link href={hrefWithBranch(`/${companyId}/purchases/invoices/${doc.originalInvoiceId}`, branch)}><bdi dir="ltr">{doc.originalNumber ?? ""}</bdi></Link> : "—" },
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
      ) : <Text>{t("creditOnly")}</Text>}
      {doc.notes ? <Text variant="meta">{doc.notes}</Text> : null}
      <Text variant="meta">{t("noUndo")}</Text>
    </Stack>
  );
}
