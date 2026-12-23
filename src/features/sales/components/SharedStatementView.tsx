import { createTranslator } from "next-intl";
import type { ReactNode } from "react";
import { getLocale, getTranslations } from "next-intl/server";
import arMessages from "@/i18n/ar.json";
import enMessages from "@/i18n/en.json";
import { Alert } from "@/components/ui/Alert";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintDocument, PrintTable } from "@/components/ui/PrintDocument";
import type { PrintColumn } from "@/components/ui/PrintDocument";
import { PageHeader } from "@/components/ui/text";
import { paperCurrency } from "@/lib/print/money";
import { paperName } from "@/types/party";
import { letterheadFrom } from "@/components/print-letterhead";
import type { SharedStatement } from "@/types/share";
import { statementViewModel } from "./shared-statement";
import type { StatementRow } from "./shared-statement";

/**
 * A customer's statement behind a share link (T7-C): the copy frozen when the link was made. It says «كشف حساب حتى <date>» and, in a
 * notice of its own, that it is a copy as of that day and not the live balance; it refuses a statement that covers part of the account, and says when it is cut at 2000 lines. It shows what public_document_view returned and nothing else: the customer's name, no tax
 * number, no phone, no id. The sheet is the unified print document (PrintDocument): on A4 and on a phone.
 */
export async function SharedStatementView({ doc, both = false }: { doc: SharedStatement; both?: boolean }) {
  const [tHere, locale, tpHere] = await Promise.all([getTranslations("share.statement"), getLocale(), getTranslations("printDoc")]);
  const tAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "share.statement" });
  const tEn = createTranslator({ locale: "en", messages: enMessages, namespace: "share.statement" });
  const t = (both ? (k: Parameters<typeof tAr>[0], v?: Record<string, string | number>) => `${tAr(k, v)} · ${tEn(k, v)}` : tHere) as typeof tHere;
  const tpAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "printDoc" });
  const tpEn = createTranslator({ locale: "en", messages: enMessages, namespace: "printDoc" });
  const tp = (both ? (k: Parameters<typeof tpAr>[0]) => `${tpAr(k)} · ${tpEn(k)}` : tpHere) as typeof tpHere;
  const m = statementViewModel(doc, locale === "en" && !both);
  // M3: the company's legal name (else its name), tax number, commercial registration and contact, when set
  const letterhead = await letterheadFrom(doc.company, null, { both });

  // a statement of part of the account cannot be made any more; one that arrives anyway is refused, never shown as the customer's balance
  if (m.branchScoped) {
    return (
      <Stack gap="lg">
        <PageHeader eyebrow={<bdi>{letterhead.company.title}</bdi>} title={t("title")} />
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
  const columns: PrintColumn<Line>[] = [
    { key: "date", header: t("date"), cell: (r) => <bdi dir="ltr">{r.date}</bdi> },
    { key: "reference", header: t("reference"), cell: (r) => r.reference },
    { key: "debit", header: t("debit"), num: true, cell: (r) => (r.debit ? <bdi dir="ltr">{r.debit}</bdi> : "") },
    { key: "credit", header: t("credit"), num: true, cell: (r) => (r.credit ? <bdi dir="ltr">{r.credit}</bdi> : "") },
    { key: "balance", header: t("balance"), num: true, cell: (r) => <bdi dir="ltr">{r.balance}</bdi> },
  ];

  return (
    <Stack gap="lg">
      <NoPrint><Actions><PrintAction label={t("print")} paper="a4" running={`${t("title")} ${m.asOf} · ${m.customer}`} /></Actions></NoPrint>
      <PrintDocument
        screen
        {...letterhead}
        title={t("title")}
        number={m.asOf}
        numberTerm={null} // the day it is true for, the first row
        data={{ title: tp("box.statement"), rows: [
          { term: t("asOf"), value: <bdi dir="ltr">{m.asOf}</bdi> },
          { term: t("period"), value: <bdi dir="ltr">{m.from} — {m.to}</bdi> },
          { term: tp("currency"), value: <bdi dir="ltr">{paperCurrency(doc.document.currency, locale === "en" && !both)}</bdi> },
        ] }}
        party={{ title: tp("box.customer"), rows: [{ term: t("customer"), value: <bdi>{paperName(m.customer, doc.customer.name_en, { en: locale === "en", both })}</bdi> }] }}
        // a copy as of a day, never read as the live balance (Review Focus 2); cut at 2000 lines, it says so before any figure
        notice={<>{t("frozen", { date: m.asOf })}{m.truncated ? <><br />{t("truncated")}</> : null}</>}
        footer={t("issuedBy")}
      >
        {(close) => <PrintTable close={close} label={t("linesLabel")} columns={columns} rows={lines} rowKey={(r) => r.key} foot={{
          reference: t("closing"),
          debit: <bdi dir="ltr">{m.debitTotal}</bdi>,
          credit: <bdi dir="ltr">{m.creditTotal}</bdi>,
          balance: <bdi dir="ltr" data-testid="statement-closing">{m.closing}</bdi>,
        }} />}
      </PrintDocument>
    </Stack>
  );
}
