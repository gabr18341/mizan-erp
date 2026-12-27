"use client";

import { useTranslations } from "next-intl";
import { FieldError } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DateInput } from "@/components/ui/DateInput";
import { RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { List, ListItem } from "@/components/ui/List";
import { Heading, Text } from "@/components/ui/text";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { CashBoxRef } from "@/types/sales";
import { dueHint } from "../purchase-model";
import type { Extra } from "./PurchaseInvoiceForm";
import { money } from "./format";

/**
 * The parts of a purchase invoice only the full form shows (fetched with it, never with the merchant's quick form: M-10): the supplier's
 * invoice number and date, the due date (M2: filled from the date + the supplier's terms until the person picks a day; «تلقائي» gives the
 * automatic date back, an emptied field is sent as automatic), and the rate of a USD invoice (changed only with purchases.rate.override).
 */
export function InvoiceHeaderFields({ invoiceNo, supplierDate, invoiceDate, dueDate, dueMode, termsDays, onDueAuto, rate, currency, today, usdRate, canRate, errors, onChange }: {
  invoiceNo: string; invoiceDate: string; /** T009: the date on the supplier's own invoice ("" = none) */ supplierDate: string; rate: string; currency: "SDG" | "USD"; today: string; usdRate: string | null; canRate: boolean;
  /** the due date shown (the chosen day, else the automatic one) */
  dueDate: string; dueMode: "auto" | "chosen" | "empty"; termsDays: number | null; onDueAuto: () => void;
  errors: Record<string, string>; onChange: (p: { invoiceNo?: string; supplierDate?: string; invoiceDate?: string; rate?: string; dueDate?: string }) => void;
}) {
  const t = useTranslations("purchases.invoice");
  const ui = useUiMessages();
  // M2 (review finding 3): only null terms are "no terms"; 0 days are terms of 0 days (due on the invoice date)
  const hint = dueHint(dueMode, termsDays);
  return (
    <>
      <Row>
        <TextInput label={t("supplierInvoiceNo")} value={invoiceNo} onChange={(e) => onChange({ invoiceNo: e.target.value })} maxLength={60} dir="ltr"
          autoComplete="off" hint={t("supplierInvoiceNoHint")} error={errors.supplier_invoice_no} />
        {/* no `max`, as the due date below: a day after today must reach the form's own sentence */}
        <DateInput label={t("supplierInvoiceDate")} value={supplierDate} onChange={(v) => onChange({ supplierDate: v })} messages={ui.date}
          hint={t("supplierInvoiceDateHint")} error={errors.supplier_invoice_date} />
      </Row>
      <Row>
        <DateInput label={t("invoiceDate")} value={invoiceDate} onChange={(v) => onChange({ invoiceDate: v })} messages={ui.date} max={today}
          hint={t("invoiceDateHint")} error={errors.invoice_date} />
        {/* no `min`: a day before the invoice date must reach the form (it is refused there, field.dueBefore), not turn into "" = automatic */}
        <DateInput label={t("dueDate")} value={dueDate} onChange={(v) => onChange({ dueDate: v })} messages={ui.date}
          hint={hint === "chosen" ? t("dueDateChosen") : supplierDate ? (hint === "days" ? t("dueDateAutoSupplier", { days: termsDays ?? 0 }) : t(hint === "zero" ? "dueDateAutoSupplierZero" : "dueDateAutoSupplierDay"))
            : hint === "zero" ? t("dueDateAutoZero") : hint === "noTerms" ? t("dueDateAutoNoTerms")
            : t("dueDateAuto", { days: termsDays ?? 0 })} error={errors.due_date} />
        {dueMode === "auto" ? null : <Button type="button" variant="ghost" icon="undo" onClick={onDueAuto}>{t("dueDateReset")}</Button>}
      </Row>
      {currency === "USD" ? (
        <TextInput label={t("rate")} value={rate} onChange={(e) => onChange({ rate: e.target.value })} inputMode="decimal" dir="ltr" autoComplete="off"
          disabled={!canRate} error={errors.exchange_rate} hint={canRate ? (usdRate ? t("rateHint", { rate: usdRate }) : t("rateNone")) : t("rateWho")} />
      ) : null}
    </>
  );
}

/** T013: the goods come in with the invoice, or later against receipt notes; what the later one cannot do yet is said before it is chosen. */
export function ReceiptModeFields({ later, arrival, errors, onChange }: {
  later: boolean; arrival: string; errors: Record<string, string>; onChange: (p: { later?: boolean; arrival?: string }) => void;
}) {
  const t = useTranslations("purchases.receipt");
  const ui = useUiMessages();
  return (
    <Stack>
      <RadioGroup legend={t("legend")} name="receipt-mode" value={later ? "later" : "immediate"} onChange={(v) => onChange({ later: v === "later" })}
        options={[{ value: "immediate", label: t("immediate") }, { value: "later", label: t("later") }]} errors={[errors.receipt_mode]} />
      <Text variant="meta">{t("laterHint")}</Text>
      <Text variant="meta">{t("notYet")}</Text>
      {later ? <DateInput label={t("expected")} value={arrival} onChange={(v) => onChange({ arrival: v })} messages={ui.date} hint={t("expectedHint")} error={errors.expected_arrival_date} /> : null}
    </Stack>
  );
}

/** Transport and clearance costs (q2): in pounds, paid from a box or added to the supplier, and their share of each line by value. */
export function ExtrasCard({ extras, onChange, boxes, newKey, shares, error }: {
  extras: Extra[]; onChange: (xs: Extra[]) => void; boxes: CashBoxRef[]; newKey: () => string;
  shares: { key: string; item: string; amount: string }[]; error?: string;
}) {
  const t = useTranslations("purchases.invoice");
  const set = (key: string, p: Partial<Extra>) => onChange(extras.map((y) => (y.key === key ? { ...y, ...p } : y)));
  return (
    <Card>
      <Stack>
        <Heading>{t("extras")}</Heading>
        <Text variant="meta">{t("extrasIntro")}</Text>
        <FieldError>{error}</FieldError>
        {extras.map((x, i) => (
          <Row key={x.key}>
            <TextInput label={t("extraDescription")} value={x.description} maxLength={200} onChange={(e) => set(x.key, { description: e.target.value })} />
            <TextInput label={t("extraAmount")} value={x.amount} inputMode="decimal" dir="ltr" onChange={(e) => set(x.key, { amount: e.target.value })} />
            <Select label={t("extraPaidBy")} value={x.paidBy} onChange={(e) => set(x.key, { paidBy: e.target.value as Extra["paidBy"] })}
              options={[{ value: "cash", label: t("extraCash") }, { value: "supplier", label: t("extraSupplier") }]} />
            {x.paidBy === "cash" ? (
              <Select label={t("box")} value={x.cashAccountId} onChange={(e) => set(x.key, { cashAccountId: e.target.value })}
                options={[{ value: "", label: t("defaultBox") }, ...boxes.map((b) => ({ value: b.id, label: b.name }))]} />
            ) : null}
            <Button type="button" variant="ghost" icon="trash" onClick={() => onChange(extras.filter((y) => y.key !== x.key))}>{t("removeExtra", { n: i + 1 })}</Button>
          </Row>
        ))}
        {extras.length < 20 ? <Button type="button" variant="ghost" icon="plus" onClick={() => onChange([...extras, { key: newKey(), description: "", amount: "", paidBy: "cash", cashAccountId: "" }])}>{t("addExtra")}</Button> : null}
        {shares.length > 0 ? (
          <Stack data-testid="extra-shares">
            <List>{shares.map((s) => <ListItem key={s.key}>{t("shareOf", { item: s.item, amount: money(s.amount, "SDG") })}</ListItem>)}</List>
          </Stack>
        ) : null}
      </Stack>
    </Card>
  );
}
