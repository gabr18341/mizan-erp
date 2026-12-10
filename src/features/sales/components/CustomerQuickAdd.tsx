"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Dialog } from "@/components/ui/Dialog";
import { Form } from "@/components/ui/Form";
import { Row } from "@/components/ui/layout";
import { Select, TextInput } from "@/components/ui/inputs";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { Currency, CustomerRow } from "@/types/sales";
import { saveCustomerAction } from "../actions";
import { checkCustomerPhone } from "../customer-model";
import { customerErrorsOf } from "./customer-errors";
import type { CustomerErrors } from "./customer-errors";

/**
 * «أضف عميلاً» from the sale form (nav round N1): name, phone and currency in a small dialog, saved by the same action as the customers
 * screen (customer_upsert); the new customer is handed back to be chosen at once. Credit limit and branches are set later on his page.
 * The sale form mounts it only while open (lazy-loaded), outside its own <form>: closing it drops what was typed.
 */
export function CustomerQuickAdd({ companyId, open, onClose, onAdded }: {
  companyId: string; open: boolean; onClose: () => void; onAdded: (c: CustomerRow) => void;
}) {
  const t = useTranslations("sales.customers");
  const tc = useTranslations("sales.customers.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const [name, setName] = useState("");
  const [phone, setPhone] = useState("");
  const [currency, setCurrency] = useState<Currency>("SDG");
  const [pending, setPending] = useState(false);
  const [errors, setErrors] = useState<CustomerErrors>({ form: null, fields: {} });
  const check = checkCustomerPhone(phone);

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pending) return;
    const fields: Record<string, string> = {};
    if (name.trim() === "") fields.name = tc("field.name");
    if (check.kind === "invalid") fields.phone = tc("field.phone");
    if (Object.keys(fields).length > 0) return setErrors({ form: null, fields });
    setErrors({ form: null, fields: {} });
    setPending(true);
    let stale = false;
    const res = await saveCustomerAction({ companyId, name: name.trim(), currency, ...(check.value ? { phone: check.value } : {}) })
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    setPending(false);
    if (res?.ok) {
      onAdded({ id: res.data.id, code: res.data.code, name: name.trim(), phone: check.value, currency, isCash: false, priceListId: null });
      setName(""); setPhone(""); setCurrency("SDG");
      return;
    }
    setErrors(res ? customerErrorsOf(tc, te, res, ["name", "phone", "currency"]) : { form: te(stale ? "staleVersion" : "network"), fields: {} });
  }

  return (
    <Dialog open={open} onClose={onClose} title={t("quick.title")} closeLabel={c("cancel")} dismissible={!pending}>
      <Form onSubmit={(e) => void submit(e)}>
        <Text variant="meta">{t("quick.hint")}</Text>
        {errors.form ? <Alert tone="error">{errors.form}</Alert> : null}
        <TextInput label={t("name")} value={name} onChange={(e) => setName(e.target.value)} maxLength={200} autoComplete="off" error={errors.fields.name} />
        <TextInput label={t("phone")} value={phone} onChange={(e) => setPhone(e.target.value)} type="tel" inputMode="tel" dir="ltr" autoComplete="off" maxLength={40}
          hint={check.value !== null && check.value !== phone.trim() ? t("phoneSaved", { phone: check.value }) : t("phoneHint")} error={errors.fields.phone} />
        <Select label={t("currency")} value={currency} onChange={(e) => setCurrency(e.target.value as Currency)} error={errors.fields.currency}
          options={[{ value: "SDG", label: t("currencySDG") }, { value: "USD", label: t("currencyUSD") }]} />
        <Row>
          <Button variant="primary" type="submit" pending={pending} pendingLabel={t("saving")}>{t("save")}</Button>
        </Row>
      </Form>
    </Dialog>
  );
}
