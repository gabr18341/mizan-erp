"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { Select, TextInput, Textarea } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import type { ActionResult } from "@/lib/actions/result";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { updateCompanySettingsAction } from "../actions";
import { PrintSettings } from "./PrintSettings";
import { CompanyLogo } from "./CompanyLogo";
import {
  PLACEHOLDERS, TEMPLATE_KINDS, receiptPayload, scalePayload, storedReceipt, storedScale, storedTemplates, templatePayload, templatePreview,
  templateProblem, testLabel,
} from "./company-settings-model";
import type { ReceiptForm, ScaleForm, TemplateKind } from "./company-settings-model";

/** The server's field errors of a section ({field:'<key>.<sub>', code}) by sub-key. */
function serverFields(res: ActionResult<unknown> | undefined, key: string): Record<string, string> {
  if (!res || res.ok) return {};
  const errors = (res.detail as { errors?: { field: string; code: string }[] } | undefined)?.errors ?? [];
  return Object.fromEntries(errors.filter((e) => e.field === key || e.field.startsWith(`${key}.`)).map((e) => [e.field.slice(key.length + 1) || "_", e.code]));
}

/**
 * «إعدادات الشركة» (nav round N4 item 5): the WhatsApp texts (with their placeholders and a live preview), the scale-label format (with a
 * label test read by the till's own reader), the receipt (58 / 80 mm, footer) and the logo printed on it (T004 follow-ups Task 6). Each section
 * is saved on its own through company_update_settings, replacing that key whole. Only settings.manage opens the page (N4a re-review N5: no
 * read-only view).
 */
export function CompanySettings({ companyId, stored }: {
  companyId: string; stored: { whatsappTemplate: unknown; scaleBarcode: unknown; receipt: unknown; /** T009 */ invoiceFooter?: unknown; printBankAccounts?: unknown; logo?: { path: string; url: string | null } | null };
}) {
  return (
    <Stack gap="lg">
      <Templates companyId={companyId} stored={storedTemplates(stored.whatsappTemplate)} />
      <Scale companyId={companyId} stored={storedScale(stored.scaleBarcode)} isSet={!!stored.scaleBarcode} />
      <PrintSettings companyId={companyId} footer={stored.invoiceFooter} accounts={stored.printBankAccounts} />
      <Receipt companyId={companyId} stored={storedReceipt(stored.receipt)} />
      <CompanyLogo companyId={companyId} stored={stored.logo ?? null} />
    </Stack>
  );
}

function Templates({ companyId, stored }: { companyId: string; stored: Partial<Record<TemplateKind, string>> }) {
  const t = useTranslations("settings.company");
  const ts = useTranslations("sales.share");
  const router = useRouter();
  const form = useActionForm(updateCompanySettingsAction);
  const [values, setValues] = useState<Partial<Record<TemplateKind, string>>>(stored);
  const [done, setDone] = useState(false);
  const server = serverFields(form.result, "whatsapp_template");
  const sample = { customer_name: t("sample.customer"), number: "INV-000123", total: t("sample.total"), link: "https://mizan-erp-sd.com/share/…", date: t("sample.date") };
  const appText: Record<TemplateKind, string> = { invoice: ts("invoiceText"), sales_return: ts("returnText"), customer_receipt: ts("receiptText"), statement: ts("statementText"), reminder: ts("reminderBalanceText") };
  const problems = Object.fromEntries(TEMPLATE_KINDS.map((k) => [k, templateProblem(values[k] ?? "", k)]));
  const blocked = Object.values(problems).some(Boolean);

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (blocked) return;
    setDone(false);
    const res = await form.submit({ companyId, settings: { whatsapp_template: templatePayload(values) } });
    if (res?.ok) { setDone(true); router.refresh(); }
  }

  return (
    <Card>
      <Form onSubmit={submit}>
        <Heading>{t("templates.title")}</Heading>
        <Text>{t("templates.intro")}</Text>
        {done ? <Alert tone="success">{t("saved")}</Alert> : null}
        {form.error && Object.keys(server).length === 0 ? <Alert tone="error">{form.error}</Alert> : null}
        {TEMPLATE_KINDS.map((k) => {
          const p = problems[k];
          const text = (values[k] ?? "").trim() || appText[k];
          const error = p ? t(`errors.${p.code}`, { bad: p.bad ?? "" }) : server[k] ? t(`errors.${server[k] === "placeholder" ? "placeholder" : "invalid"}`, { bad: "" }) : undefined;
          return (
            <Stack key={k}>
              <Textarea label={t(`templates.kinds.${k}`)} rows={3} maxLength={1000} value={values[k] ?? ""} placeholder={appText[k]}
                hint={t("templates.placeholders", { list: PLACEHOLDERS[k].map((x) => `{${x}}`).join(" ") })} error={error}
                onChange={(e) => { setDone(false); setValues((v) => ({ ...v, [k]: e.target.value })); }} />
              <Text variant="meta" testId={`preview-${k}`}>{t("templates.preview", { text: templatePreview(text, sample) })}</Text>
            </Stack>
          );
        })}
        <Text variant="meta">{t("templates.emptyMeans")}</Text>
        <Actions><Button variant="primary" type="submit" pending={form.pending} disabled={blocked}>{t("templates.save")}</Button></Actions>
      </Form>
    </Card>
  );
}

function Scale({ companyId, stored, isSet }: { companyId: string; stored: ScaleForm; isSet: boolean }) {
  const t = useTranslations("settings.company");
  const router = useRouter();
  const form = useActionForm(updateCompanySettingsAction);
  const [f, setF] = useState<ScaleForm>(stored);
  const [label, setLabel] = useState("");
  const [done, setDone] = useState(false);
  const local = scalePayload(f);
  const server = serverFields(form.result, "scale_barcode");
  const fieldError = (name: "prefixes" | "itemCodeLength" | "decimals", key: string) =>
    !local.ok && local.field === name ? t(`scale.errors.${name}`) : server[key] ? t(`scale.errors.${name}`) : undefined;
  const test = label.trim() ? testLabel(label, f) : null;
  const edit = (patch: Partial<ScaleForm>) => { setDone(false); setF((x) => ({ ...x, ...patch })); };

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!local.ok) return;
    setDone(false);
    const res = await form.submit({ companyId, settings: { scale_barcode: local.value } });
    if (res?.ok) { setDone(true); router.refresh(); }
  }

  return (
    <Card>
      <Form onSubmit={submit}>
        <Heading>{t("scale.title")}</Heading>
        <Text>{t("scale.intro")}</Text>
        {isSet ? null : <Text variant="meta">{t("scale.defaults")}</Text>}
        {done ? <Alert tone="success">{t("saved")}</Alert> : null}
        {form.error && Object.keys(server).length === 0 ? <Alert tone="error">{form.error}</Alert> : null}
        <TextInput label={t("scale.prefixes")} dir="ltr" value={f.prefixes} hint={t("scale.prefixesHint")}
          error={fieldError("prefixes", "prefixes")} onChange={(e) => edit({ prefixes: e.target.value })} />
        <TextInput label={t("scale.itemCodeLength")} dir="ltr" inputMode="numeric" value={f.itemCodeLength}
          error={fieldError("itemCodeLength", "item_code_length")} onChange={(e) => edit({ itemCodeLength: e.target.value })} />
        <Select label={t("scale.valueKind")} value={f.valueKind} onChange={(e) => edit({ valueKind: e.target.value as ScaleForm["valueKind"] })}
          options={[{ value: "weight", label: t("scale.weight") }, { value: "price", label: t("scale.price") }]} />
        <TextInput label={t("scale.decimals")} dir="ltr" inputMode="numeric" value={f.decimals} hint={t("scale.decimalsHint")}
          error={fieldError("decimals", "decimals")} onChange={(e) => edit({ decimals: e.target.value })} />
        <TextInput label={t("scale.test")} dir="ltr" inputMode="numeric" autoComplete="off" value={label} hint={t("scale.testHint")} onChange={(e) => setLabel(e.target.value)} />
        {test === null ? null : test === "format" ? <Alert tone="warning">{t("scale.testFormat")}</Alert>
          : test === "notScale" ? <Alert tone="warning">{t("scale.testNo")}</Alert>
          : <Alert tone="success">{t(test.kind === "weight" ? "scale.testWeight" : "scale.testPrice", { code: test.scaleCode, value: test.value })}</Alert>}
        <Actions><Button variant="primary" type="submit" pending={form.pending} disabled={!local.ok}>{t("scale.save")}</Button></Actions>
      </Form>
    </Card>
  );
}

function Receipt({ companyId, stored }: { companyId: string; stored: ReceiptForm }) {
  const t = useTranslations("settings.company");
  const router = useRouter();
  const form = useActionForm(updateCompanySettingsAction);
  const [f, setF] = useState<ReceiptForm>(stored);
  const [done, setDone] = useState(false);
  const local = receiptPayload(f);
  const server = serverFields(form.result, "receipt");

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!local.ok) return;
    setDone(false);
    const res = await form.submit({ companyId, settings: { receipt: local.value } });
    if (res?.ok) { setDone(true); router.refresh(); }
  }

  return (
    <Card>
      <Form onSubmit={submit}>
        <Heading>{t("receipt.title")}</Heading>
        <Text>{t("receipt.intro")}</Text>
        {done ? <Alert tone="success">{t("saved")}</Alert> : null}
        {form.error && Object.keys(server).length === 0 ? <Alert tone="error">{form.error}</Alert> : null}
        <Select label={t("receipt.width")} value={f.width} onChange={(e) => { setDone(false); setF((x) => ({ ...x, width: e.target.value as ReceiptForm["width"] })); }}
          options={[{ value: "80", label: t("receipt.w80") }, { value: "58", label: t("receipt.w58") }]} error={server.width ? t("errors.invalid", { bad: "" }) : undefined} />
        <Textarea label={t("receipt.footer")} rows={2} maxLength={300} value={f.footer} hint={t("receipt.footerHint")}
          error={!local.ok ? t(`errors.${local.code}`, { bad: "" }) : server.footer ? t("errors.invalid", { bad: "" }) : undefined}
          onChange={(e) => { setDone(false); setF((x) => ({ ...x, footer: e.target.value })); }} />
        <Actions><Button variant="primary" type="submit" pending={form.pending} disabled={!local.ok}>{t("receipt.save")}</Button></Actions>
      </Form>
    </Card>
  );
}
