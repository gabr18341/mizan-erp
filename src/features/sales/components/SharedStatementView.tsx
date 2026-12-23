import { createTranslator } from "next-intl";
import type { ReactNode } from "react";
import { getLocale, getTranslations } from "next-intl/server";
import arMessages from "@/i18n/ar.json";
import enMessages from "@/i18n/en.json";
import { Alert } from "@/components/ui/Alert";
import { DataTable } from "@/components/ui/DataTable";
import type { Column } from "@/components/ui/DataTable";
import { DescriptionList } from "@/components/ui/List";
import { NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import type { SharedStatement } from "@/types/share";
import { SharedCompanyIdentity } from "./SharedCompanyIdentity";
import { sharedCompanyLines } from "./shared-company";
import { statementViewModel } from "./shared-statement";
import type { StatementRow } from "./shared-statement";

const DOCUMENT_PAGE_CSS = "size: A4 portrait; margin: 14mm;";

/**
 * A customer's statement behind a share link (T7-C): the copy frozen when the link was made. It says «كشف حساب حتى <date>» and, in a
 * notice of its own, that it is a copy as of that day and not the live balance; it refuses a statement that covers part of the account, and says when it is cut at 2000 lines. It shows what public_document_view returned and nothing else: the customer's name, no tax
 * number, no phone, no id. Printable on A4 and on a phone.
 */
export async function SharedStatementView({ doc, both = false }: { doc: SharedStatement; both?: boolean }) {
  const [tHere, locale] = await Promise.all([getTranslations("share.statement"), getLocale()]);
  const tAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "share.statement" });
  const tEn = createTranslator({ locale: "en", messages: enMessages, namespace: "share.statement" });
  const t = (both ? (k: Parameters<typeof tAr>[0], v?: Record<string, string | number>) => `${tAr(k, v)} · ${tEn(k, v)}` : tHere) as typeof tHere;
  const en = locale === "en";
  const m = statementViewModel(doc);
  // M3: the company's legal name (else its name), tax number, commercial registration and contact, when set
  const seller = sharedCompanyLines(doc.company, { en, both });

  // a statement of part of the account cannot be made any more; one that arrives anyway is refused, never shown as the customer's balance
  if (m.branchScoped) {
    return (
      <Stack gap="lg">
        <PageHeader eyebrow={<bdi>{seller.title}</bdi>} title={t("title")} />
        <Alert tone="warning">{t("partialRefused")}</Alert>
      </Stack>
    );
  }

  const reference = (r: StatementRow) => <>{t(`source.${r.source}`)} <bdi dir="ltr">{r.number}</bdi></>;
  type Line = { key: string; date: string; reference: ReactNode; debit: string | null; credit: string | null; balance: string };
  const lines: Line[] = [
    { key: "opening", date: "", reference: t("opening"), debit: null, credit: null, balance: m.opening },
    ...m.rows.map((r) => ({ key: r.key, date: r.date, reference: reference(r), debit: r.debit, credit: r.credit, balance: r.balance })),
  ];
  const columns: Column<Line>[] = [
    { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{r.date}</bdi> },
    { key: "reference", header: t("reference"), kind: "name", cell: (r) => r.reference },
    { key: "debit", header: t("debit"), kind: "num", cell: (r) => (r.debit ? <bdi dir="ltr">{r.debit}</bdi> : "") },
    { key: "credit", header: t("credit"), kind: "num", cell: (r) => (r.credit ? <bdi dir="ltr">{r.credit}</bdi> : "") },
    { key: "balance", header: t("balance"), kind: "num", cell: (r) => <bdi dir="ltr">{r.balance}</bdi> },
  ];

  return (
    <Stack gap="lg">
      <PageHeader
        eyebrow={<bdi>{seller.title}</bdi>}
        title={<>{t("title")} <bdi dir="ltr">{m.asOf}</bdi></>}
        actions={<NoPrint><PrintAction label={t("print")} pageCss={DOCUMENT_PAGE_CSS} /></NoPrint>}
      />
      <SharedCompanyIdentity lines={seller} both={both} />
      {/* a copy as of a day, never read as the live balance (Review Focus 2) */}
      <Alert tone="info">{t("frozen", { date: m.asOf })}</Alert>
      {m.truncated ? <Alert tone="warning">{t("truncated")}</Alert> : null}
      <DescriptionList items={[
        { term: t("customer"), value: <bdi>{m.customer}</bdi> },
        { term: t("asOf"), value: <bdi dir="ltr">{m.asOf}</bdi> },
        { term: t("period"), value: <bdi dir="ltr">{m.from} — {m.to}</bdi> },
      ]} />
      <Stack>
        <Heading>{t("linesLabel")}</Heading>
        <DataTable label={t("linesLabel")} columns={columns} rows={lines} rowKey={(r) => r.key} footer={{
          reference: t("closing"),
          debit: <bdi dir="ltr">{m.debitTotal}</bdi>,
          credit: <bdi dir="ltr">{m.creditTotal}</bdi>,
          balance: <bdi dir="ltr" data-testid="statement-closing">{m.closing}</bdi>,
        }} />
      </Stack>
      <Text variant="meta">{t("issuedBy")}</Text>
    </Stack>
  );
}
