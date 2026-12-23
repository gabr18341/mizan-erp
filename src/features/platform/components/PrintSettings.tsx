"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { TextInput, Textarea } from "@/components/ui/inputs";
import { Actions, Row, Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { updateCompanySettingsAction } from "../actions";
import { accountsPayload, footerPayload, NO_ACCOUNT, PRINT_ACCOUNTS_MAX, PRINT_FOOTER_MAX, storedPrint } from "./company-settings-model";
import type { BankAccountForm } from "./company-settings-model";

/** What the company prints under its invoices and quotes (T009): the footer and up to two bank accounts, each saved on its own. Text for the paper alone. */
export function PrintSettings({ companyId, footer, accounts }: { companyId: string; footer: unknown; accounts: unknown }) {
  const stored = storedPrint(footer, accounts);
  return <><Footer companyId={companyId} stored={stored.footer} /><Accounts companyId={companyId} stored={stored.accounts} /></>;
}

function Footer({ companyId, stored }: { companyId: string; stored: string }) {
  const t = useTranslations("settings.company");
  const router = useRouter();
  const form = useActionForm(updateCompanySettingsAction);
  const [text, setText] = useState(stored);
  const [done, setDone] = useState(false);
  const local = footerPayload(text);
  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!local.ok) return;
    setDone(false);
    const res = await form.submit({ companyId, settings: { invoice_footer: local.value } });
    if (res?.ok) { setDone(true); router.refresh(); }
  }
  return (
    <Card>
      <Form onSubmit={submit}>
        <Heading>{t("footer.title")}</Heading>
        <Text>{t("footer.intro")}</Text>
        {done ? <Alert tone="success">{t("saved")}</Alert> : null}
        {form.error ? <Alert tone="error">{form.error}</Alert> : null}
        <Textarea label={t("footer.label")} rows={5} maxLength={PRINT_FOOTER_MAX} value={text} hint={t("footer.hint")}
          error={local.ok ? undefined : local.code === "tooLong" ? t("footer.tooLong") : t("errors.control", { bad: "" })} onChange={(e) => { setDone(false); setText(e.target.value); }} />
        <Actions><Button variant="primary" type="submit" pending={form.pending} disabled={!local.ok}>{t("footer.save")}</Button></Actions>
      </Form>
    </Card>
  );
}

const FIELDS = { bank_name: "bank", account_name: "holder", account_no: "number", iban: "iban" } as const;

function Accounts({ companyId, stored }: { companyId: string; stored: BankAccountForm[] }) {
  const t = useTranslations("settings.company");
  const router = useRouter();
  const form = useActionForm(updateCompanySettingsAction);
  const [rows, setRows] = useState<BankAccountForm[]>(stored.length ? stored : [NO_ACCOUNT]);
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [done, setDone] = useState(false);
  const edit = (i: number, patch: Partial<BankAccountForm>) => { setDone(false); setErrors({}); setRows((xs) => xs.map((x, n) => (n === i ? { ...x, ...patch } : x))); };

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    setDone(false);
    // the rows sent, by their place on the screen: a blank one between them is not sent
    const sent = rows.flatMap((r, i) => (accountsPayload([r]) ? [i] : []));
    const res = await form.submit({ companyId, settings: { print_bank_accounts: accountsPayload(rows) } });
    if (res?.ok) { setDone(true); setErrors({}); return router.refresh(); }
    const found: Record<string, string> = {};
    for (const x of ((res && !res.ok ? res.detail : undefined) as { errors?: { field: string; code: string }[] } | undefined)?.errors ?? []) {
      const m = /^print_bank_accounts\.(\d)\.(bank_name|account_name|account_no|iban)$/.exec(x.field);
      if (m) found[`${sent[Number(m[1])]}.${FIELDS[m[2] as keyof typeof FIELDS]}`] = t(x.code === "required" ? "bank.required" : m[2] === "iban" ? "bank.badIban" : m[2] === "account_no" ? "bank.badNumber" : "bank.tooLong");
    }
    setErrors(found);
  }

  return (
    <Card>
      <Form onSubmit={submit}>
        <Heading>{t("bank.title")}</Heading>
        <Text>{t("bank.intro")}</Text>
        {done ? <Alert tone="success">{t("saved")}</Alert> : null}
        {form.error && Object.keys(errors).length === 0 ? <Alert tone="error">{form.error}</Alert> : null}
        {rows.map((r, i) => (
          <Stack key={i}>
            {rows.length > 1 ? <Text variant="label">{t("bank.nth", { n: i + 1 })}</Text> : null}
            <Row>
              <TextInput label={t("bank.bank")} value={r.bank} maxLength={100} autoComplete="off" onChange={(e) => edit(i, { bank: e.target.value })} error={errors[`${i}.bank`]} />
              <TextInput label={t("bank.holder")} value={r.holder} maxLength={200} autoComplete="off" onChange={(e) => edit(i, { holder: e.target.value })} error={errors[`${i}.holder`]} />
            </Row>
            <Row>
              <TextInput label={t("bank.number")} value={r.number} maxLength={40} dir="ltr" autoComplete="off" onChange={(e) => edit(i, { number: e.target.value })} error={errors[`${i}.number`]} />
              <TextInput label={t("bank.iban")} value={r.iban} maxLength={50} dir="ltr" autoComplete="off" onChange={(e) => edit(i, { iban: e.target.value })} error={errors[`${i}.iban`]} />
            </Row>
            <div><Button type="button" variant="ghost" onClick={() => { setDone(false); setErrors({}); setRows((xs) => (xs.length > 1 ? xs.filter((_, n) => n !== i) : [NO_ACCOUNT])); }}>{t("bank.remove")}</Button></div>
          </Stack>
        ))}
        {rows.length < PRINT_ACCOUNTS_MAX ? <div><Button type="button" variant="ghost" icon="plus" onClick={() => setRows((xs) => [...xs, NO_ACCOUNT])}>{t("bank.add")}</Button></div> : null}
        <Actions><Button variant="primary" type="submit" pending={form.pending}>{t("bank.save")}</Button></Actions>
      </Form>
    </Card>
  );
}
