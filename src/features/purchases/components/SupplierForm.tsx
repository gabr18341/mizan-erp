"use client";

import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Text } from "@/components/ui/text";
import { Card } from "@/components/ui/Card";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { Fieldset, Select, Textarea, TextInput } from "@/components/ui/inputs";
import { Actions, Row, Stack } from "@/components/ui/layout";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { SupplierRow } from "@/types/purchases";
import { deactivateSupplierAction, saveSupplierAction } from "../actions";
import { NO_PURCHASE_ERRORS, purchaseErrorsOf } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";

const SHOWN = ["name", "code", "phone", "address", "currency", "payment_terms_days", "notes"] as const;

/** Whole days 0..3650 or empty (no terms: an invoice is due on its date). */
export function parseTerms(text: string): { ok: true; value: number | null } | { ok: false } {
  const t = text.trim();
  if (t === "") return { ok: true, value: null };
  if (!/^\d{1,4}$/.test(t) || Number(t) > 3650) return { ok: false };
  return { ok: true, value: Number(t) };
}

/**
 * A supplier's card (PRD 05 §2): name, code, phone, address, currency, payment terms, notes; stop and reactivate. A stopped supplier
 * keeps his balance and can still be paid and returned to; new orders and invoices refuse him (20270120000002 C). Writing needs
 * purchases.suppliers.manage: others read the card. `back` (a fix link opened it, e.g. «أضف الهاتف» on an order) is offered after saving.
 */
function SupplierFormBody({ companyId, supplier, canManage, back, focus, links }: {
  companyId: string; supplier: SupplierRow | null; canManage: boolean; back?: string | null; focus?: "phone" | null;
  links?: { statement?: string; pay?: string; newOrder?: string; quickBuy?: string };
}) {
  const created = useFormCreated();
  const t = useTranslations("purchases.suppliers");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const router = useRouter();
  const [name, setName] = useState(supplier?.name ?? "");
  const [code, setCode] = useState(supplier?.code ?? "");
  const [phone, setPhone] = useState(supplier?.phone ?? "");
  const [address, setAddress] = useState(supplier?.address ?? "");
  const [currency, setCurrency] = useState<"SDG" | "USD">(supplier?.currency ?? "SDG");
  const [terms, setTerms] = useState(supplier?.paymentTermsDays === null || supplier?.paymentTermsDays === undefined ? "" : String(supplier.paymentTermsDays));
  const [notes, setNotes] = useState(supplier?.notes ?? "");
  const [errors, setErrors] = useState<PurchaseErrors>(NO_PURCHASE_ERRORS);
  const [notice, setNotice] = useState<string | null>(null);
  const [pending, setPending] = useState(false);
  const [confirmStop, setConfirmStop] = useState(false);
  const phoneRef = useRef<HTMLInputElement>(null);
  useEffect(() => { if (focus === "phone") phoneRef.current?.focus(); }, [focus]);

  function failed(res: Awaited<ReturnType<typeof saveSupplierAction>> | undefined, stale: boolean) {
    setErrors(res ? purchaseErrorsOf(tp, te, res, { shown: SHOWN }) : { ...NO_PURCHASE_ERRORS, form: te(stale ? "staleVersion" : "network") });
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pending || !canManage) return;
    setNotice(null);
    const fields: Record<string, string> = {};
    const days = parseTerms(terms);
    if (name.trim() === "") fields.name = t("field.name");
    if (/\s/.test(code.trim())) fields.code = t("field.code");
    if (phone.trim() !== "" && !/^[+0-9][0-9 ()+-]{3,29}$/.test(phone.trim())) fields.phone = t("field.phone");
    if (!days.ok) fields.payment_terms_days = t("field.terms");
    if (Object.keys(fields).length > 0) return setErrors({ ...NO_PURCHASE_ERRORS, fields });
    setErrors(NO_PURCHASE_ERRORS);
    setPending(true);
    let stale = false;
    const body = {
      companyId, ...(supplier ? { id: supplier.id } : {}), name: name.trim(), code: code.trim() || (supplier ? supplier.code : null),
      phone: phone.trim() || null, address: address.trim() || null, notes: notes.trim() || null, paymentTermsDays: days.ok ? days.value : null,
      // the currency of a supplier with entries is fixed (IN_USE has_entries): sent only when it changes
      ...(!supplier || supplier.currency !== currency ? { currency } : {}),
    };
    const res = await saveSupplierAction(body).catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    if (res?.ok) {
      if (!supplier) created();
      if (back) { setNotice(t("savedReturning")); router.push(back); return; }
      setPending(false);
      if (!supplier) return router.push(`/${companyId}/purchases/suppliers/${res.data.id}?saved=1`);
      setNotice(t("saved"));
      router.refresh();
      return;
    }
    setPending(false);
    failed(res, stale);
  }

  async function setActive(active: boolean) {
    if (!supplier || pending) return;
    setConfirmStop(false);
    setNotice(null);
    setErrors(NO_PURCHASE_ERRORS);
    setPending(true);
    let stale = false;
    const res = await (active ? saveSupplierAction({ companyId, id: supplier.id, isActive: true }) : deactivateSupplierAction({ companyId, supplierId: supplier.id }))
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    setPending(false);
    if (res?.ok) {
      if (active && back) { setNotice(t("reactivatedReturning")); router.push(back); return; }
      setNotice(active ? t("reactivated") : t("stopped"));
      router.refresh();
    } else failed(res as Awaited<ReturnType<typeof saveSupplierAction>> | undefined, stale);
  }

  return (
    <Form onSubmit={submit} gap="lg">
      {notice ? <Alert tone="success" action={back && !pending ? <Button variant="ghost" href={back}>{t("returnBack")}</Button> : undefined}>{notice}</Alert> : null}
      {errors.form ? <Alert tone="error" action={<FixLink refusal={errors.refusal} />}>{errors.form}</Alert> : null}
      {supplier && !supplier.isActive ? (
        <Alert tone="warning" action={canManage ? <Button disabled={pending} onClick={() => void setActive(true)}>{t("reactivate")}</Button> : undefined}>{t("inactiveBanner")}</Alert>
      ) : null}
      {!canManage ? <Alert tone="info">{t("readOnly")}</Alert> : null}
      <Card>
        <Fieldset disabled={!canManage || pending}>
          <Row>
            <TextInput label={t("name")} value={name} onChange={(e) => setName(e.target.value)} maxLength={200} required autoComplete="off" error={errors.fields.name} />
            <TextInput label={t("code")} value={code} onChange={(e) => setCode(e.target.value)} maxLength={30} dir="ltr" autoComplete="off"
              hint={supplier ? undefined : t("codeHint")} error={errors.fields.code} />
          </Row>
          <Row>
            <TextInput label={t("phone")} value={phone} onChange={(e) => setPhone(e.target.value)} type="tel" inputMode="tel" dir="ltr" autoComplete="off"
              maxLength={30} ref={phoneRef} hint={t("phoneHint")} error={errors.fields.phone} />
            <TextInput label={t("address")} value={address} onChange={(e) => setAddress(e.target.value)} maxLength={500} autoComplete="off" error={errors.fields.address} />
          </Row>
          <Row>
            <Select label={t("currency")} value={currency} onChange={(e) => setCurrency(e.target.value as "SDG" | "USD")} error={errors.fields.currency}
              hint={supplier ? t("currencyFixed") : t("currencyHint")} options={[{ value: "SDG", label: t("currencySDG") }, { value: "USD", label: t("currencyUSD") }]} />
            <TextInput label={t("terms")} value={terms} onChange={(e) => setTerms(e.target.value)} inputMode="numeric" dir="ltr" autoComplete="off"
              hint={t("termsHint")} error={errors.fields.payment_terms_days} />
          </Row>
          <Textarea label={t("notes")} value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={1000} error={errors.fields.notes} />
        </Fieldset>
      </Card>
      <Stack>
        {canManage ? <Button variant="primary" type="submit" block pending={pending} pendingLabel={t("saving")}>{t("save")}</Button> : null}
        <Actions>
          {links?.quickBuy ? <Button variant="ghost" icon="cart" href={links.quickBuy}>{t("quickBuy")}</Button> : null}
          {links?.newOrder ? <Button variant="ghost" icon="clipboard" href={links.newOrder}>{t("newOrder")}</Button> : null}
          {links?.pay ? <Button variant="ghost" icon="cash" href={links.pay}>{t("pay")}</Button> : null}
          {links?.statement ? <Button variant="ghost" icon="book" href={links.statement}>{t("statement")}</Button> : null}
          {canManage && supplier?.isActive ? <Button variant="danger" disabled={pending} onClick={() => setConfirmStop(true)}>{t("stop")}</Button> : null}
          {back ? <Button variant="ghost" href={back}>{c("back")}</Button> : null}
        </Actions>
      </Stack>
      <ConfirmDialog open={confirmStop} tone="warning" title={t("stopTitle")} description={t("stopWarning")} onClose={() => setConfirmStop(false)}
        onConfirm={() => void setActive(false)} confirmLabel={t("stopConfirm")} cancelLabel={c("cancel")} pending={pending}>
        <Text>{t("stopDetail")}</Text>
      </ConfirmDialog>
    </Form>
  );
}

/** SupplierForm that opens empty on the next visit after a successful create (FreshForm, final fix wave 2). */
export function SupplierForm(props: Parameters<typeof SupplierFormBody>[0]) {
  return <FreshForm><SupplierFormBody {...props} /></FreshForm>;
}
