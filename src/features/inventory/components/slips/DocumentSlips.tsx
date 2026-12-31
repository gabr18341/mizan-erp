// «الأذون المخزنية» inside a document's page (T011): what it moved, a line for each warehouse and direction, each with its slip and its paper. A server
// component of links only, so the document's page carries no more code for it.
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { NoPrint, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { List, ListItem } from "@/components/ui/List";
import { Tag } from "@/components/ui/Tag";
import { Heading, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { noteHref, notesPrintHref } from "@/lib/inventory/deliveries";
import { receiptHref, receiptsPrintHref } from "@/lib/inventory/receipts";
import { slipHref, slipPrintHref } from "@/lib/inventory/slips";
import type { TransferShortage } from "@/lib/inventory/slips";
import type { SlipRow } from "@/types/slip";
import { KindBadge, slipWords } from "./slip-words";

export async function DocumentSlips({ companyId, branch, slips, shortages = [], receipts = false }: {
  companyId: string; branch: string | null; /** may open the papers of a purchase (T013) */ receipts?: boolean; /** null: they could not be read, and the section says so */ slips: SlipRow[] | null; /** a transfer: the lines that arrived short */ shortages?: TransferShortage[];
}) {
  if (slips?.length === 0) return null;
  const w = await slipWords();
  // the papers of a sale that stand: printed together, a sheet each
  const all = slips?.filter((s) => s.note && s.direction === "out" && !s.cancelled).length ?? 0;
  // ... and of a purchase into several warehouses (T013)
  const received = slips?.filter((s) => s.note && (s.sourceType === "purchase_invoice" || s.sourceType === "receipt_note") && s.direction === "in" && !s.cancelled) ?? [];
  return (
    <NoPrint>
      <Card>
        <Stack>
          <Heading id="document-slips">{w.t("title")}</Heading>
          {all > 1 ? <Row><Button icon="print" href={hrefWithBranch(notesPrintHref(companyId, slips!.find((s) => s.note)!.note!.invoiceId), branch)}>{w.t("printAll")}</Button></Row> : null}
          {receipts && received.length > 1 ? <Row><Button icon="print" href={hrefWithBranch(receiptsPrintHref(companyId, received[0].note!.invoiceId), branch)}>{w.t("printAll")}</Button></Row> : null}
          {slips === null ? <Alert tone="warning">{w.t("unreadable")}</Alert> : (
          <List>
            {slips.map((s) => (
              <ListItem key={s.id}>
                <Row>
                  <KindBadge slip={s} w={w} />
                  {/* a delivery note is called by its number, and has a page of its own (T012) */}
                  {s.note?.kind === "later" && s.sourceType === "receipt_note" && s.direction === "in" && receipts
                    ? <><Link href={hrefWithBranch(receiptHref(companyId, s.note.id), branch)}><bdi dir="ltr">{s.note.number}</bdi></Link><Text as="span">{w.warehouse(s)}</Text></>
                    : s.note?.kind === "later" && s.sourceType !== "receipt_note" && s.direction === "out"
                    ? <><Link href={hrefWithBranch(noteHref(companyId, s.note.id), branch)}><bdi dir="ltr">{s.note.number}</bdi></Link><Text as="span">{w.warehouse(s)}</Text></>
                    : <Link href={hrefWithBranch(slipHref(companyId, s.id), branch)}>{w.warehouse(s)}</Link>}
                  {s.note?.kind !== "immediate" ? null : receipts && s.sourceType === "purchase_invoice"
                    ? <Link href={hrefWithBranch(receiptHref(companyId, s.note.id), branch)}><bdi dir="ltr">{s.note.number}</bdi></Link>
                    : <Text as="span" variant="meta"><bdi dir="ltr">{s.note.number}</bdi></Text>}
                  {s.reversal ? <Tag>{w.t("reversal")}</Tag> : null}
                  {s.cancelled ? <Tag>{w.t("cancelled")}</Tag> : null}
                  <Text as="span" variant="meta">{w.t("itemCount", { count: s.items })}</Text>
                  <Button icon="print" href={hrefWithBranch(slipPrintHref(companyId, s.id), branch)}>{w.t("print")}</Button>
                </Row>
              </ListItem>
            ))}
          </List>
          )}
          {slips && shortages.length > 0 ? (
            <Text variant="meta" testId="transfer-shortage">
              {w.t("shortage", { lines: shortages.map((s) => w.t("shortageLine", { item: w.name(s), sent: s.sent, received: s.received, missing: s.missing, unit: w.name({ nameAr: s.unitAr, nameEn: s.unitEn }) })).join(w.locale === "en" ? "; " : "؛ ") })}
            </Text>
          ) : null}
        </Stack>
      </Card>
    </NoPrint>
  );
}
