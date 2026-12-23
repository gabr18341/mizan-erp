import { createTranslator } from "next-intl";
import { getLocale, getTranslations } from "next-intl/server";
import arMessages from "@/i18n/ar.json";
import enMessages from "@/i18n/en.json";
import { Actions, NoPrint, Stack } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { PrintDocument, PrintFacts, PrintHeading, PrintTable } from "@/components/ui/PrintDocument";
import { Text } from "@/components/ui/text";
import { amountWords, letterheadFrom } from "@/components/print-letterhead";
import { moneyOn } from "@/lib/print/money";
import type { SharedPayslip } from "@/types/share";
import { slipRows } from "../hr-model";

/**
 * A payslip behind a share link, or printed inside the app with the company's `logo` (H10, carry 5; migration 20270120000009 D): the employee's own pay for the month and nothing else - no
 * bank account, no id, no employer contribution, no adjustment reason. What he earned, then what came off, the net, what was paid. A
 * correction slip says it carries the month's corrections only (the corrected run's number is not part of the public page). Printable on
 * A4 and on a phone.
 */
export async function SharedPayslipView({ doc, both = false, logo = null }: { doc: SharedPayslip; both?: boolean; logo?: string | null }) {
  const [tHere, tpHere, locale] = await Promise.all([getTranslations("share.payslip"), getTranslations("printDoc"), getLocale()]);
  const money = moneyOn(locale === "en" && !both);
  const tAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "share.payslip" });
  const tEn = createTranslator({ locale: "en", messages: enMessages, namespace: "share.payslip" });
  const t = (both ? (k: Parameters<typeof tAr>[0], v?: Record<string, string | number>) => `${tAr(k, v)} · ${tEn(k, v)}` : tHere) as typeof tHere;
  const tpAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "printDoc" });
  const tpEn = createTranslator({ locale: "en", messages: enMessages, namespace: "printDoc" });
  const tp = (both ? (k: Parameters<typeof tpAr>[0]) => `${tpAr(k)} · ${tpEn(k)}` : tpHere) as typeof tpHere;
  const d = doc.document;
  const slip = slipRows(d);
  // M3: the employer's legal identity, and the branch
  const letterhead = await letterheadFrom(doc.company, logo, { branch: doc.branch, both });
  const owed = Number(slip.owed) > 0;
  const words = await amountWords(slip.net, "SDG", { both });
  return (
    <Stack gap="lg">
      <NoPrint><Actions><PrintAction label={t("print")} paper="a4" running={d.number} /></Actions></NoPrint>
      <PrintDocument
        screen
        {...letterhead}
        title={t("title")}
        number={d.month}
        numberTerm={tp("month")}
        data={{ title: tp("box.payslip"), rows: [{ term: t("number"), value: <bdi dir="ltr">{d.number}</bdi> }] }}
        party={{ title: tp("box.employee"), rows: [
          { term: t("employee"), value: <bdi data-testid="slip-employee">{doc.employee.name}</bdi> },
          { term: t("code"), value: <bdi dir="ltr">{doc.employee.code}</bdi> },
        ] }}
        notice={d.kind === "correction" ? t("correction", { month: d.month }) : null}
        totals={[
          { term: t("net"), value: <bdi dir="ltr">{money(slip.net)}</bdi>, grand: true },
          { term: t("paid"), value: <bdi dir="ltr" data-testid="slip-paid">{money(d.paid_amount)}</bdi> },
          ...(owed ? [{ term: t("owed"), value: <bdi dir="ltr">{money(slip.owed)}</bdi> }] : []),
        ]}
        words={words}
        notes={[{ label: "", value: <Text variant="meta">{t("privacy")}</Text> }]}
        signatures={[tp("sign.employee"), tp("sign.accountant")]}
        footer={t("issuedBy")}
      >
        <PrintFacts items={[
          ...(d.kind === "regular" ? [
            { term: t("daysServed"), value: <bdi dir="ltr">{d.days_served}</bdi> },
            ...(Number(d.absent_days) > 0 ? [{ term: t("absentDays"), value: <bdi dir="ltr">{d.absent_days}</bdi> }] : []),
            ...(d.late_minutes > 0 ? [{ term: t("lateMinutes"), value: <bdi dir="ltr">{d.late_minutes}</bdi> }] : []),
            ...(Number(d.overtime_hours) > 0 ? [{ term: t("overtimeHours"), value: <bdi dir="ltr">{d.overtime_hours}</bdi> }] : []),
          ] : []),
          ...(d.salary_currency === "USD" ? [{ term: t("usdSalary"), value: <bdi dir="ltr">{money(d.salary_basic, "USD")}</bdi> }] : []),
        ]} />
        <PrintTable label={t("linesLabel")} rows={slip.rows} rowKey={(r) => r.key} rowTestId={(r) => `slip-${r.key}`} columns={[
          { key: "what", header: t("item"), cell: (r) => t(`row.${r.key}`) },
          { key: "amount", header: t("amount"), num: true, cell: (r) => <bdi dir="ltr">{r.sign < 0 ? "−" : "+"}{money(r.amount)}</bdi> },
        ]} foot={{ what: t("net"), amount: <bdi dir="ltr" data-testid="slip-net">{money(slip.net)}</bdi> }} />
        {doc.lines.length > 0 ? (
          <>
            <PrintHeading>{t("componentsLabel")}</PrintHeading>
            <PrintTable label={t("componentsLabel")} rows={doc.lines} rowKey={(l) => `${l.kind}-${l.code}`} columns={[
              { key: "name", header: t("item"), cell: (l) => <bdi>{l.name_ar}</bdi> },
              { key: "kind", header: t("kind"), cell: (l) => t(`lineKind.${l.kind}`) },
              { key: "amount", header: t("amount"), num: true, cell: (l) => <bdi dir="ltr">{money(l.amount)}</bdi> },
            ]} />
          </>
        ) : null}
        {doc.adjustments.length > 0 ? (
          <PrintFacts items={doc.adjustments.map((a) => ({ term: t(`adjKind.${a.kind}`), value: <bdi dir="ltr">{money(a.amount)}</bdi> }))} />
        ) : null}
      </PrintDocument>
    </Stack>
  );
}
