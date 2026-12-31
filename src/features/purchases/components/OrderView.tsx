import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { FixLink } from "@/components/ui/FixLink";
import { Link } from "@/components/ui/Link";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintDocument, PrintTable } from "@/components/ui/PrintDocument";
import { partyRows } from "@/components/print-letterhead";
import type { Letterhead } from "@/components/print-letterhead";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { OrderDetail } from "@/types/purchases";
import { loadRows, loadWords } from "@/components/print-load";
import { loadTotals } from "@/lib/inventory/load-totals";
import { OrderActions } from "./OrderActions";
import { day, money, qty } from "./format";
import { PartyIdentityHint } from "@/components/PartyIdentityHint";
import { hasPartyIdentity } from "@/types/party";
import { hrefWithBranch } from "@/lib/branch/current-branch";

/**
 * One purchase order: what was ordered and received, the note the supplier sees, the expected prices (cost: shown to this member only),
 * and the actions — send to the supplier, print, receive it on an invoice, change it while open, close it.
 */
export async function OrderView({ companyId, branch, order, can, phoneHref, letterhead }: {
  /** the shell's current branch, kept by the links (R42) */
  branch: string | null;
  companyId: string; order: OrderDetail; can: { write: boolean; invoice: boolean }; phoneHref: string | null;
  /** unified printing: the company's letterhead (identity and logo) on the printed order */
  letterhead: Letterhead;
}) {
  const [t, ts, tp] = await Promise.all([getTranslations("purchases.orders"), getTranslations("purchases.status"), getTranslations("printDoc")]);
  const open = order.status === "draft" || order.status === "sent" || order.status === "partly_received";
  const tone = order.status === "received" ? "posted" : order.status === "closed" || order.status === "cancelled" ? "cancelled" : order.status === "draft" ? "draft" : "neutral";
  const stopped = order.status === "closed" || order.status === "cancelled";
  const running = stopped || order.status === "draft" ? `${ts(order.status)} · ${order.number}` : order.number;
  return (
    <>
      <NoPrint>
        <Stack gap="lg">
          <PageHeader eyebrow={t("eyebrow")} title={t("titleOf", { number: order.number })}
            actions={<><StatusBadge tone={tone}>{ts(order.status)}</StatusBadge><PrintAction label={t("print")} paper="a4" scope="document" running={running} /></>} />
              {order.closeReason ? <Alert tone="info">{t("closedBecause", { reason: order.closeReason })}</Alert> : null}
          {open && !order.supplierActive ? <Alert tone="warning" action={<FixLink fix={{ id: "supplier", recordId: order.supplierId }} />}>{t("supplierStopped")}</Alert> : null}
          {open && !order.warehouseActive ? <Alert tone="warning" action={<FixLink fix={{ id: "warehouseStopped" }} />}>{t("warehouseStopped")}</Alert> : null}
          <FactGrid columns={3} items={[
            { label: t("supplier"), icon: "user", value: <Link href={hrefWithBranch(`/${companyId}/purchases/suppliers/${order.supplierId}`, branch)}><bdi>{order.supplierName}</bdi></Link>,
              hint: hasPartyIdentity(order.partyIdentity) ? <PartyIdentityHint identity={order.partyIdentity} /> : undefined },
            { label: t("date"), icon: "calendar", value: <bdi dir="ltr">{day(order.orderDate)}</bdi> },
            { label: t("expected"), icon: "clock", value: order.expectedDate ? <bdi dir="ltr">{day(order.expectedDate)}</bdi> : "—" },
            { label: t("warehouse"), icon: "warehouse", value: <bdi>{order.warehouseName}</bdi>, hint: order.warehouseAddress ? <bdi>{order.warehouseAddress}</bdi> : undefined },
            { label: t("source"), icon: "info", value: t(`sourceKind.${order.source}`) },
          ]} />
          <Stack>
            <Heading>{t("items")}</Heading>
            <DataTable label={t("items")} rows={order.lines} rowKey={(l) => l.id} rowAttrs={(l) => ({ "data-testid": `poline-${l.itemCode}` })} columns={[
              { key: "item", header: t("item"), kind: "name", cell: (l) => <bdi>{l.itemName}</bdi> },
              { key: "qty", header: t("qty"), kind: "num", cell: (l) => <bdi dir="ltr">{`${qty(l.qty)} ${l.unitName}`}</bdi> },
              { key: "received", header: t("received"), kind: "num", cell: (l) => <bdi dir="ltr">{qty(l.receivedQty)}</bdi> },
              // T013: on a posted purchase that is received later: neither to buy again nor in stock
              { key: "transit", header: t("inTransit"), kind: "num", hidden: !order.lines.some((l) => l.inTransitQty), cell: (l) => <bdi dir="ltr">{qty(l.inTransitQty ?? 0)}</bdi> },
              { key: "price", header: t("expectedPrice"), kind: "num", cell: (l) => (l.unitCost === null ? "—" : <bdi dir="ltr">{money(l.unitCost, order.currency)}</bdi>) },
            ]} />
          </Stack>
          {order.notes ? <Card tone="ice"><Stack><Text variant="label">{t("notes")}</Text><Text>{order.notes}</Text><Text variant="meta">{t("notesHint")}</Text></Stack></Card> : null}
          <Stack>
            <Actions>
              {open && can.invoice ? <Button variant="primary" icon="receipt" href={hrefWithBranch(`/${companyId}/purchases/invoices/new?order=${order.id}`, branch)}>{t("receive")}</Button> : null}
              {(order.status === "draft" || order.status === "sent") && can.write && !order.invoiced ? <Button icon="clipboard" href={hrefWithBranch(`/${companyId}/purchases/orders/new?order=${order.id}`, branch)}>{t("edit")}</Button> : null}
            </Actions>
            {can.write ? (
              <OrderActions companyId={companyId} orderId={order.id} number={order.number} status={order.status} supplierName={order.supplierName}
                phone={order.supplierPhone} phoneHref={phoneHref} canWrite={can.write} />
            ) : null}
          </Stack>
        </Stack>
      </NoPrint>
      {/* unified printing: the order as the supplier receives it on paper. The expected price is never on it: «السعر المتوقع لك وحدك: لا يظهر
          للمورد» (priceNote), the rule of the share page too */}
      <PrintDocument
        {...letterhead}
        title={tp("kind.purchaseOrder")}
        number={order.number}
        data={{ title: tp("box.purchaseOrder"), rows: [
          { term: t("date"), value: <bdi dir="ltr">{day(order.orderDate)}</bdi> },
          ...(order.expectedDate ? [{ term: t("expected"), value: <bdi dir="ltr">{day(order.expectedDate)}</bdi> }] : []),
          { term: t("warehouse"), value: <bdi>{order.warehouseName}</bdi> },
          ...(order.warehouseAddress ? [{ term: tp("delivery"), value: <bdi>{order.warehouseAddress}</bdi> }] : []),
          ...loadRows(loadTotals(order.lines), loadWords(tp)),
        ] }}
        // the phone is the supplier's of today, the one the order is sent to
        party={{ title: tp("box.supplier"), rows: partyRows(t("supplier"), { ...order.partyIdentity, name: order.supplierName, phone: order.supplierPhone }, letterhead.labels) }}
        status={{ label: ts(order.status), tone: order.status === "draft" ? "draft" : stopped ? "void" : "ok" }}
        notice={order.closeReason ? t("closedBecause", { reason: order.closeReason }) : null}
        notes={order.notes ? [{ label: t("notes"), value: <bdi>{order.notes}</bdi> }] : []}
        signatures={[tp("sign.preparedBy"), tp("sign.approvedBy"), tp("sign.supplier")]}
        footer={letterhead.footer}
      >
        {(close) => (
          <PrintTable close={close} label={t("items")} rows={order.lines} rowKey={(l) => l.id} numbered columns={[
            { key: "item", header: t("item"), cell: (l) => <bdi>{l.itemName}</bdi> },
            { key: "hs", header: tp("hsCode"), hidden: !order.lines.some((l) => l.hsCode), cell: (l) => (l.hsCode ? <bdi dir="ltr">{l.hsCode}</bdi> : "—") },
            { key: "qty", header: t("qty"), num: true, cell: (l) => <bdi dir="ltr">{`${qty(l.qty)} ${l.unitName}`}</bdi> },
            { key: "received", header: t("received"), num: true, hidden: !order.lines.some((l) => Number(l.receivedQty) !== 0), cell: (l) => <bdi dir="ltr">{qty(l.receivedQty)}</bdi> },
          ]} />
        )}
      </PrintDocument>
    </>
  );
}
