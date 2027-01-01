// The expenses distributed over a shipment (T013 PR 4a), drawn by the server on the purchase's page and, for who sees costs, on a receipt note's; and the word of it on the expense's own page.
import { getLocale, getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FactGrid } from "@/components/ui/FactGrid";
import { Actions, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import type { DistributionRow, DistributionSource, EntryDistributions } from "@/types/distributions";
import type { PurchaseInvoiceDetail } from "@/types/purchases";
import { DistributeButton, ImportButton } from "./DistributeButtons";
import { day, money } from "./format";

export type OpensExpense = { /** may open a journal; a voucher */ journals: boolean; vouchers: boolean };
/** The page of an expense, or null for who may not open it. */
export function expenseHref(companyId: string, s: { sourceType: string; sourceId: string; entryId: string }, opens: OpensExpense): string | null {
  if (s.sourceType === "voucher") return opens.vouchers ? `/${companyId}/accounting/vouchers/${s.sourceId}` : null;
  return opens.journals ? `/${companyId}/accounting/journals/${s.entryId}` : null;
}
const cents = (v: number) => parseUnits(String(v), 2) ?? BigInt(0);
const sum = (xs: number[]) => money(unitsToFixed(xs.reduce((s, v) => s + cents(v), BigInt(0)), 2));

export async function DistributionsSection({ companyId, branch, rows, invoiceId, userId, canAct, isImport, opens, note }: {
  companyId: string; branch: string | null; rows: DistributionRow[]; invoiceId: string; userId: string | null;
  /** may post purchases, and the purchase is posted and received later */ canAct: boolean; isImport: boolean; opens: OpensExpense;
  /** on a receipt note's page: the note, and its lines of the purchase with their names */ note?: { id: string; lines: { id: string; name: string }[] };
}) {
  const [t, locale] = await Promise.all([getTranslations("purchases.distributions"), getLocale()]);
  const en = locale === "en";
  const standing = rows.filter((r) => r.status === "posted");
  if (rows.length === 0 && !canAct && !isImport) return null;
  const at = { companyId, userId, invoiceId, ...(note ? { noteId: note.id } : {}), known: Object.fromEntries(rows.flatMap((r) => r.requests.map((x) => [x, r.number]))) };
  const source = (s: DistributionSource) => {
    if (s.hidden) return <>{t("otherBranch")} · <bdi dir="ltr">{money(s.amount)}</bdi></>;
    const href = expenseHref(companyId, s, opens), number = <bdi dir="ltr">{s.number}</bdi>;
    return <>{en && s.nameEn ? s.nameEn : s.nameAr} · {href ? <Link href={hrefWithBranch(href, branch)}>{number}</Link> : number} · {t(`by.${s.basis}`)} · <bdi dir="ltr">{money(s.amount)}</bdi></>;
  };
  return (
    <Stack>
      <Heading>{t("section")}</Heading>
      {rows.length === 0 ? <Text variant="meta">{t(isImport ? "noneYetImport" : "noneYet")}</Text> : (
        <DataTable label={t("section")} rows={rows} rowKey={(r) => r.id} rowState={(r) => (r.status === "cancelled" ? "inactive" : undefined)} rowAttrs={(r) => ({ "data-testid": `distribution-${r.number}` })} columns={[
          { key: "number", header: t("number"), kind: "name", cell: (r) => <><bdi dir="ltr">{r.number}</bdi> · <bdi dir="ltr">{day(r.date)}</bdi>{r.status === "cancelled" ? <> <StatusBadge tone="cancelled">{t("cancelled")}</StatusBadge></> : null}
            {r.createdBy ? <Text variant="meta">{t("by_", { name: r.createdBy })}</Text> : null}
            {r.replaces ? <Text variant="meta">{t("replaces", { number: r.replaces })}</Text> : null}
            {r.status === "cancelled" ? <Text variant="meta">{r.replacedBy ? t("replacedBy", { number: r.replacedBy, date: day(r.cancelDate) }) : t("cancelledOn", { date: day(r.cancelDate) })} <bdi>{r.cancelReason}</bdi></Text> : null}
            {r.notes ? <Text variant="meta"><bdi>{r.notes}</bdi></Text> : null}</> },
          { key: "expenses", header: t("expenses"), cell: (r) => r.sources.map((s) => <Text key={s.lineNo}>{source(s)}</Text>) },
          { key: "amount", header: t("total"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.amount)}</bdi> },
          { key: "transit", header: t("transit"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.transit)}</bdi> },
          { key: "inventory", header: t("inventory"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.inventory)}</bdi> },
          { key: "cogs", header: t("cogs"), kind: "num", cell: (r) => <bdi dir="ltr">{money(r.cogs)}</bdi> },
          { key: "loss", header: t("loss"), kind: "num", hidden: !rows.some((r) => r.loss > 0), cell: (r) => <bdi dir="ltr">{money(r.loss)}</bdi> },
          // a distribution of an expense this member cannot reach is cancelled whole, never edited by who sees a part of it
          { key: "actions", header: t("actions"), kind: "actions", hidden: !canAct, cell: (r) => <Actions>
            <DistributeButton at={at} row={r} shown={r.status === "posted" && r.sources.every((s) => !s.hidden)} /><DistributeButton at={at} row={r} what="expenseCancel" shown={r.status === "posted"} /></Actions> },
        ]} />
      )}
      {standing.length > 0 ? <Text variant="meta">{t("partsWhen")}</Text> : null}
      {note && standing.length > 0 ? (
        <>
          <DataTable label={t("noteShares")} rows={note.lines} rowKey={(l) => l.id} footer={{ item: t("shipment"), share: <bdi dir="ltr" data-testid="shipment-expenses">{sum(standing.map((r) => r.amount))}</bdi> }} columns={[
            { key: "item", header: t("item"), kind: "name", cell: (l) => <bdi>{l.name}</bdi> },
            { key: "share", header: t("noteShares"), kind: "num", cell: (l) => <bdi dir="ltr">{sum(standing.flatMap((r) => r.sources.flatMap((s) => s.shares.filter((h) => h.invoiceLineId === l.id).map((h) => h.amount))))}</bdi> },
          ]} />
        </>
      ) : null}
      {canAct ? <Actions><DistributeButton at={at} shown /></Actions> : null}
    </Stack>
  );
}

/** «بيانات الاستيراد» of a dollar purchase received later; the tick and its fields are changed in a small window. */
export async function ImportCard({ companyId, inv, canEdit }: { companyId: string; inv: PurchaseInvoiceDetail; canEdit: boolean }) {
  const t = await getTranslations("purchases.import4a");
  const of = inv.importOf;
  if (!of || inv.currency !== "USD" || inv.receiptMode !== "later" || (!of.isImport && (!canEdit || inv.status === "cancelled"))) return null;
  const text = (v: string | null) => (v ? <bdi dir="ltr">{v}</bdi> : "—");
  return (
    <Card>
      <Stack>
        <Heading>{t("title")}</Heading>
        {of.isImport ? <FactGrid columns={3} items={[{ label: t("incoterm"), value: text(of.incoterm) }, { label: t("billOfLading"), value: text(of.billOfLading) }, { label: t("customsNo"), value: text(of.customsNo) }]} /> : <Text variant="meta">{t("notImport")}</Text>}
        {canEdit && inv.status !== "cancelled" ? <Actions><ImportButton companyId={companyId} invoiceId={inv.id} now={of} /></Actions> : null}
      </Stack>
    </Card>
  );
}

/** On the page of a voucher or a journal: how much of it was distributed, and over which shipments. Text alone. */
export async function DistributedNote({ companyId, branch, of }: { companyId: string; /** the shell's, kept by the links */ branch: string | null; of: EntryDistributions }) {
  const t = await getTranslations("purchases.distributions");
  return (
    <Alert tone="info">
      <span data-testid="distributed-note">{t("ofExpense", { distributed: money(of.distributed), remaining: money(of.remaining) })}</span>
      {of.rows.map((r) => <Text key={r.number}><bdi dir="ltr">{r.number}</bdi> · {r.invoiceId ? <Link href={hrefWithBranch(`/${companyId}/purchases/invoices/${r.invoiceId}`, branch)}><bdi dir="ltr">{r.invoiceNumber}</bdi></Link> : t("otherShipment")} · <bdi dir="ltr">{money(r.amount)}</bdi></Text>)}
    </Alert>
  );
}
