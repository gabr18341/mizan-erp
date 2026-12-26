"use client";

import { useRouter } from "next/navigation";
import { recordedIn } from "@/lib/actions/recorded-read";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed } from "@/lib/hooks/useCreateOnce";
import { similarFields } from "@/lib/actions/similar";
import type { SimilarField } from "@/lib/actions/similar";
import type { CreateOnce } from "@/lib/hooks/useCreateOnce";
import { useTranslations } from "next-intl";
import { useState } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Dialog } from "@/components/ui/Dialog";
import { Form } from "@/components/ui/Form";
import { Row } from "@/components/ui/layout";
import { RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { Currency, CustomerRow, CustomerType, DuplicateIdentity } from "@/types/sales";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { saveCustomerAction } from "../actions";
import { checkCustomerPhone, checkLegalText, duplicateWarnings, legalFieldsShown } from "../customer-model";
import { customerErrorsOf } from "./customer-errors";
import type { CustomerErrors } from "./customer-errors";
import { DuplicateNotice } from "./DuplicateNotice";

/**
 * «أضف عميلاً» from the sale form (nav round N1): name, phone and currency in a small dialog, saved by the same action as the customers
 * screen (customer_upsert); the new customer is handed back to be chosen at once. Credit limit and branches are set later on his page.
 * The sale form mounts it only while open (lazy-loaded), outside its own <form>: closing it drops what was typed.
 * M5: the type (starting at `defaultType`, the company's) and, for a company, the tax number; nothing else of the legal data here. A tax
 * number typed before the type is switched to individual stays shown and is sent until it is cleared (fix round 1, I3: never dropped unseen).
 * A tax number another customer holds is saved and said before the new customer is handed back («تابع»).
 */
export function CustomerQuickAdd({ companyId, once, doc, open, onClose, onAdded, defaultType = "individual" }: {
  /** the form's: this dialog is made anew at each opening, what a lost answer left is not forgotten */
  companyId: string; once: CreateOnce;
  /** the document he is chosen for */
  doc: "invoice" | "quote";
  open: boolean; onClose: () => void; onAdded: (c: CustomerRow, known?: boolean) => void; defaultType?: CustomerType;
}) {
  const t = useTranslations("sales.customers");
  const tc = useTranslations("sales.customers.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const [name, setName] = useState("");
  const [phone, setPhone] = useState("");
  const [currency, setCurrency] = useState<Currency>("SDG");
  const [customerType, setCustomerType] = useState<CustomerType>(defaultType);
  const [taxNumber, setTaxNumber] = useState("");
  // M5: saved, but another customer holds its tax number: said first, handed back on «تابع»
  const [added, setAdded] = useState<{ row: CustomerRow; dups: DuplicateIdentity[]; similar: SimilarField[]; again: boolean } | null>(null);
  const [pending, setPending] = useState(false);
  const router = useRouter();
  /** the customer that was named, as he is stored: taking him never carries what was typed here */
  const found = recordedIn(once.earlierOf() ?? undefined)?.row as CustomerRow | undefined;
  const [errors, setErrors] = useErrorState<CustomerErrors>({ form: null, fields: {} });
  const check = checkCustomerPhone(phone);
  const taxShown = legalFieldsShown(customerType, { taxNumber }).includes("taxNumber");

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pending) return;
    const fields: Record<string, string> = {};
    if (name.trim() === "") fields.name = tc("field.name");
    if (check.kind === "invalid") fields.phone = tc("field.phone");
    const tax = taxShown ? checkLegalText("taxNumber", taxNumber) : ({ ok: true, value: null } as const);
    if (!tax.ok) fields.taxNumber = tc("field.taxNumber");
    if (Object.keys(fields).length > 0) return setErrors({ form: null, fields });
    setErrors({ form: null, fields: {} });
    setPending(true);
    let stale = false;
    const res = await saveCustomerAction(once.send({ companyId, name: name.trim(), currency, customerType, ...(check.value ? { phone: check.value } : {}),
      ...(tax.ok && tax.value ? { taxNumber: tax.value } : {}) }))
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    setPending(false);
    const named = once.refused(res);
    if (res?.ok) {
      const row: CustomerRow = { id: res.data.id, code: res.data.code, name: name.trim(), phone: check.value, currency, isCash: false, priceListId: null };
      const dups = duplicateWarnings(res.warnings), again = replayed(res), similar = similarFields(again, res.warnings);
      setName(""); setPhone(""); setCurrency("SDG"); setCustomerType(defaultType); setTaxNumber("");
      if (dups.length + similar.length) return setAdded({ row, dups, similar, again });
      onAdded(row, again);
      return;
    }
    // made by an earlier press, or by this one: the customers read again show him
    if (named) { router.refresh(); return; }
    if (!res && !stale) router.refresh();
    setErrors(res ? customerErrorsOf(tc, te, res, ["name", "phone", "currency", "customerType", "taxNumber"]) : { form: te(stale ? "staleVersion" : "network"), fields: {} });
  }

  if (added) {
    return (
      <Dialog open={open} onClose={() => onAdded(added.row, added.again)} title={t("quick.title")} closeLabel={t("quick.continue")} tone="warning">
        <Text>{added.again ? te("recorded.before") : t("quick.added", { name: added.row.name, doc })}</Text>
        {added.dups.length ? <DuplicateNotice companyId={companyId} duplicates={added.dups} links={false} /> : null}
        {added.similar.map((x) => <Alert key={x} tone="warning">{t(x === "tax_number" ? "dup.someTax" : "dup.someCr")}</Alert>)}
        <Row>
          <Button variant="primary" onClick={() => onAdded(added.row, added.again)}>{t("quick.continue")}</Button>
        </Row>
      </Dialog>
    );
  }

  return (
    <Dialog open={open} onClose={onClose} title={t("quick.title")} closeLabel={c("cancel")} dismissible={!pending}>
      <Form onSubmit={(e) => void submit(e)}>
        <Text variant="meta">{t("quick.hint")}</Text>
        <RecordedBefore answer={once.earlierOf()} use={found ? <Button type="button" onClick={() => { once.settle(); onAdded(found, true); }}>{t("quick.useFound")}</Button> : undefined} />
        <ErrorAlert error={errors.form} />
        <TextInput label={t("name")} value={name} onChange={(e) => setName(e.target.value)} maxLength={200} autoComplete="off" error={errors.fields.name} />
        <TextInput label={t("phone")} value={phone} onChange={(e) => setPhone(e.target.value)} type="tel" inputMode="tel" dir="ltr" autoComplete="off" maxLength={40}
          hint={check.value !== null && check.value !== phone.trim() ? t("phoneSaved", { phone: check.value }) : t("phoneHint")} error={errors.fields.phone} />
        <Select label={t("currency")} value={currency} onChange={(e) => setCurrency(e.target.value as Currency)} error={errors.fields.currency}
          options={[{ value: "SDG", label: t("currencySDG") }, { value: "USD", label: t("currencyUSD") }]} />
        <RadioGroup legend={t("type")} name="quick-customer-type" value={customerType} onChange={(v) => setCustomerType(v as CustomerType)}
          errors={[errors.fields.customerType]}
          options={[{ value: "individual", label: t("typeIndividual") }, { value: "company", label: t("typeCompany") }]} />
        {taxShown ? (
          <TextInput label={t("taxNumber")} value={taxNumber} onChange={(e) => setTaxNumber(e.target.value)} maxLength={80} dir="ltr" autoComplete="off"
            hint={t("quick.taxHint")} error={errors.fields.taxNumber} />
        ) : null}
        <Row>
          <Button variant="primary" type="submit" pending={pending} pendingLabel={t("saving")}>{t("save")}</Button>
        </Row>
      </Form>
    </Dialog>
  );
}
