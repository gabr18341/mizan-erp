import { createTranslator } from "next-intl";
import { getLocale, getTranslations } from "next-intl/server";
import arMessages from "@/i18n/ar.json";
import enMessages from "@/i18n/en.json";
import { Alert } from "@/components/ui/Alert";
import { DataTable } from "@/components/ui/DataTable";
import { DescriptionList } from "@/components/ui/List";
import { NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { Heading, PageHeader, Text } from "@/components/ui/text";
import { formatMoneyText } from "@/lib/money/decimal-text";
import type { SharedPayslip } from "@/types/share";
import { SharedCompanyIdentity } from "@/features/sales/components/SharedCompanyIdentity";
import { sharedCompanyLines } from "@/features/sales/components/shared-company";
import { slipRows } from "../hr-model";

const DOCUMENT_PAGE_CSS = "size: A4 portrait; margin: 14mm;";
const money = (v: number | string) => formatMoneyText(String(v), "SDG", { audience: "merchant" });

/**
 * A payslip behind a share link (H10, carry 5; migration 20270120000009 D): the employee's own pay for the month and nothing else - no
 * bank account, no id, no employer contribution, no adjustment reason. What he earned, then what came off, the net, what was paid. A
 * correction slip says it carries the month's corrections only (the corrected run's number is not part of the public page). Printable on
 * A4 and on a phone.
 */
export async function SharedPayslipView({ doc, both = false }: { doc: SharedPayslip; both?: boolean }) {
  const [tHere, locale] = await Promise.all([getTranslations("share.payslip"), getLocale()]);
  const tAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "share.payslip" });
  const tEn = createTranslator({ locale: "en", messages: enMessages, namespace: "share.payslip" });
  const t = (both ? (k: Parameters<typeof tAr>[0], v?: Record<string, string | number>) => `${tAr(k, v)} · ${tEn(k, v)}` : tHere) as typeof tHere;
  const en = locale === "en";
  const d = doc.document;
  const slip = slipRows(d);
  const branchName = doc.branch ? (en && doc.branch.name_en ? doc.branch.name_en : doc.branch.name_ar) : null;
  const branchLine = [branchName, doc.branch?.address, doc.branch?.phone].filter(Boolean).join(" · ");
  // M3: the company's legal name (else its name), tax number, commercial registration and contact, when set
  const seller = sharedCompanyLines(doc.company, { en, both });
  const owed = Number(slip.owed) > 0;
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={<bdi>{seller.title}</bdi>} title={<>{t("title")} <bdi dir="ltr">{d.month}</bdi></>} intro={branchLine ? <bdi>{branchLine}</bdi> : undefined}
        actions={<NoPrint><PrintAction label={t("print")} pageCss={DOCUMENT_PAGE_CSS} /></NoPrint>} />
      <SharedCompanyIdentity lines={seller} both={both} />
      {d.kind === "correction" ? <Alert tone="info">{t("correction", { month: d.month })}</Alert> : null}
      <DescriptionList items={[
        { term: t("employee"), value: <bdi data-testid="slip-employee">{doc.employee.name}</bdi> },
        { term: t("code"), value: <bdi dir="ltr">{doc.employee.code}</bdi> },
        { term: t("number"), value: <bdi dir="ltr">{d.number}</bdi> },
        ...(d.kind === "regular" ? [
          { term: t("daysServed"), value: <bdi dir="ltr">{d.days_served}</bdi> },
          ...(Number(d.absent_days) > 0 ? [{ term: t("absentDays"), value: <bdi dir="ltr">{d.absent_days}</bdi> }] : []),
          ...(d.late_minutes > 0 ? [{ term: t("lateMinutes"), value: <bdi dir="ltr">{d.late_minutes}</bdi> }] : []),
          ...(Number(d.overtime_hours) > 0 ? [{ term: t("overtimeHours"), value: <bdi dir="ltr">{d.overtime_hours}</bdi> }] : []),
        ] : []),
        ...(d.salary_currency === "USD" ? [{ term: t("usdSalary"), value: <bdi dir="ltr">{d.salary_basic} USD</bdi> }] : []),
      ]} />
      <DataTable label={t("linesLabel")} rows={slip.rows} rowKey={(r) => r.key} rowAttrs={(r) => ({ "data-testid": `slip-${r.key}` })} columns={[
        { key: "what", header: t("item"), kind: "name", rowHeader: true, cell: (r) => t(`row.${r.key}`) },
        { key: "amount", header: t("amount"), kind: "num", cell: (r) => <bdi dir="ltr">{r.sign < 0 ? "−" : "+"}{money(r.amount)}</bdi> },
      ]} footer={{ what: t("net"), amount: <bdi dir="ltr" data-testid="slip-net">{money(slip.net)}</bdi> }} />
      {doc.lines.length > 0 ? (
        <Stack>
          <Heading>{t("componentsLabel")}</Heading>
          <DataTable label={t("componentsLabel")} rows={doc.lines} rowKey={(l) => `${l.kind}-${l.code}`} columns={[
            { key: "name", header: t("item"), kind: "name", cell: (l) => <bdi>{l.name_ar}</bdi> },
            { key: "kind", header: t("kind"), cell: (l) => t(`lineKind.${l.kind}`) },
            { key: "amount", header: t("amount"), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.amount)}</bdi> },
          ]} />
        </Stack>
      ) : null}
      {doc.adjustments.length > 0 ? (
        <DescriptionList items={doc.adjustments.map((a) => ({ term: t(`adjKind.${a.kind}`), value: <bdi dir="ltr">{money(a.amount)}</bdi> }))} />
      ) : null}
      <DescriptionList items={[
        { term: t("paid"), value: <bdi dir="ltr" data-testid="slip-paid">{money(d.paid_amount)}</bdi> },
        ...(owed ? [{ term: t("owed"), value: <bdi dir="ltr">{money(slip.owed)}</bdi> }] : []),
      ]} />
      <Text variant="meta">{t("privacy")}</Text>
      <Text variant="meta">{t("issuedBy")}</Text>
    </Stack>
  );
}
