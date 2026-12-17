"use client";

import { useTranslations } from "next-intl";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DateInput } from "@/components/ui/DateInput";
import { Select, TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { List, ListItem } from "@/components/ui/List";
import { Heading, Text } from "@/components/ui/text";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { CashBoxRef } from "@/types/sales";
import type { Extra } from "./PurchaseInvoiceForm";
import { money } from "./format";

/**
 * The parts of a purchase invoice only the full form shows (fetched with it, never with the merchant's quick form: M-10): the supplier's
 * invoice number and date, and the rate of a USD invoice (changed only with purchases.rate.override).
 */
export function InvoiceHeaderFields({ invoiceNo, invoiceDate, rate, currency, today, usdRate, canRate, errors, onChange }: {
  invoiceNo: string; invoiceDate: string; rate: string; currency: "SDG" | "USD"; today: string; usdRate: string | null; canRate: boolean;
  errors: Record<string, string>; onChange: (p: { invoiceNo?: string; invoiceDate?: string; rate?: string }) => void;
}) {
  const t = useTranslations("purchases.invoice");
  const ui = useUiMessages();
  return (
    <>
      <Row>
        <TextInput label={t("supplierInvoiceNo")} value={invoiceNo} onChange={(e) => onChange({ invoiceNo: e.target.value })} maxLength={60} dir="ltr"
          autoComplete="off" hint={t("supplierInvoiceNoHint")} error={errors.supplier_invoice_no} />
        <DateInput label={t("invoiceDate")} value={invoiceDate} onChange={(v) => onChange({ invoiceDate: v })} messages={ui.date} max={today}
          hint={t("invoiceDateHint")} error={errors.invoice_date} />
      </Row>
      {currency === "USD" ? (
        <TextInput label={t("rate")} value={rate} onChange={(e) => onChange({ rate: e.target.value })} inputMode="decimal" dir="ltr" autoComplete="off"
          disabled={!canRate} error={errors.exchange_rate} hint={canRate ? (usdRate ? t("rateHint", { rate: usdRate }) : t("rateNone")) : t("rateWho")} />
      ) : null}
    </>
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
        {error ? <Alert tone="error">{error}</Alert> : null}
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
