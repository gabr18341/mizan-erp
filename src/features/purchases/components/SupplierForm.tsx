"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { similarFields } from "@/lib/actions/similar";
import type { SimilarField } from "@/lib/actions/similar";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert, WarningAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Form } from "@/components/ui/Form";
import { Fieldset, Select, Textarea, TextInput } from "@/components/ui/inputs";
import { Actions, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { Heading, Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { parseAmountInput } from "@/lib/money/parse";
import { withReturn } from "@/lib/nav/return-path";
import type { PartyCategory } from "@/types/party";
import type { SupplierBank, SupplierKind, SupplierRow } from "@/types/purchases";
import { deactivateSupplierAction, saveSupplierAction } from "../actions";
import {
  SUPPLIER_BANK_FIELDS, SUPPLIER_EXTRA_MAX, SUPPLIER_ID_FIELDS, memberName, storedSupplierExtra, supplierDuplicates, supplierExtraPayload, supplierExtraProblems, zonedDay,
} from "../supplier-identity-model";
import type { SupplierDuplicate, SupplierExtraField, SupplierExtraForm } from "../supplier-identity-model";
import { day } from "./format";
import { NO_PURCHASE_ERRORS, purchaseErrorsOf } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";
import { carryBranch } from "@/lib/branch/current-branch";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";

const SHOWN = ["name", "code", "phone", "address", "currency", "payment_terms_days", "notes", "supplier_kind", "country", "category_id", "credit_limit", ...SUPPLIER_ID_FIELDS, ...SUPPLIER_BANK_FIELDS] as const;
const ALL_EXTRA: readonly SupplierExtraField[] = [...SUPPLIER_ID_FIELDS, ...SUPPLIER_BANK_FIELDS];
/** The form's keys of supplier_upsert's M6 fields (schemas.ts names) */
const INPUT_KEY: Record<SupplierExtraField, "taxNumber" | "commercialRegistration" | "contactName" | "email" | "bankName" | "bankAccountNo" | "iban"> = {
  tax_number: "taxNumber", commercial_registration: "commercialRegistration", contact_name: "contactName", email: "email",
  bank_name: "bankName", bank_account_no: "bankAccountNo", iban: "iban",
};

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
 * M6 (20270121000006): the legal data (tax number, commercial registration), the contact (person, e-mail) and the bank data (bank, local
 * account number or Bankak, IBAN). `bank` undefined = the member may not read the bank data (only purchases.suppliers.manage or
 * purchases.payment.post): the section is not shown and none of its keys is sent; null = none recorded. Only the fields that changed are
 * sent. A tax number or registration another supplier holds is saved with a warning naming him (the save is never refused for it).
 */
function SupplierFormBody({ companyId, supplier, canManage, back, focus, links, bank, zone = "Africa/Khartoum", categories = [], countries = [] }: {
  companyId: string; supplier: SupplierRow | null; canManage: boolean; back?: string | null; focus?: "phone" | null;
  links?: { statement?: string; pay?: string; newOrder?: string; quickBuy?: string };
  bank?: SupplierBank | null; zone?: string;
  /** T009: the supplier categories (the stopped ones too) and the countries by their name in the page's language */
  categories?: PartyCategory[]; countries?: { value: string; label: string }[];
}) {
  const created = useFormCreated();
  const keepBranch = useKeepBranch();
  const t = useTranslations("purchases.suppliers");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const roles = useTranslations("roles");
  const router = useRouter();
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const locale = useLocale();
  const [name, setName] = useState(supplier?.name ?? "");
  const [code, setCode] = useState(supplier?.code ?? "");
  const [phone, setPhone] = useState(supplier?.phone ?? "");
  const [address, setAddress] = useState(supplier?.address ?? "");
  const [currency, setCurrency] = useState<"SDG" | "USD">(supplier?.currency ?? "SDG");
  const [terms, setTerms] = useState(supplier?.paymentTermsDays === null || supplier?.paymentTermsDays === undefined ? "" : String(supplier.paymentTermsDays));
  const [kind, setKind] = useState<string>(supplier?.supplierKind ?? "");
  const [country, setCountry] = useState(supplier?.country ?? "");
  const [categoryId, setCategoryId] = useState(supplier?.categoryId ?? "");
  const [limit, setLimit] = useState(supplier?.creditLimit ? parseAmountInput(supplier.creditLimit)?.replace(/(\.\d*?)0+$/, "$1").replace(/\.$/, "") ?? "" : "");
  const [notes, setNotes] = useState(supplier?.notes ?? "");
  // M6: what the form shows of the new fields, against what is stored (props: a refresh after a save brings the stored values)
  const showsBank = bank !== undefined;
  const extraFields = showsBank ? ALL_EXTRA : SUPPLIER_ID_FIELDS;
  const stored = storedSupplierExtra(supplier, bank ?? null);
  const [extra, setExtra] = useState<SupplierExtraForm>(stored);
  const [dups, setDups] = useState<SupplierDuplicate[]>([]);
  /** a repeated press: a number another supplier holds, without his name */
  const [similar, setSimilar] = useState<SimilarField[]>([]);
  const [made, setMade] = useState<string | null>(null);
  const once = useCreateOnce();
  const [errors, setErrors] = useErrorState<PurchaseErrors>(NO_PURCHASE_ERRORS);
  const [pending, setPending] = useState(false);
  const [confirmStop, setConfirmStop] = useState(false);
  const phoneRef = useRef<HTMLInputElement>(null);
  useEffect(() => { if (focus === "phone") phoneRef.current?.focus(); }, [focus]);

  function failed(res: Awaited<ReturnType<typeof saveSupplierAction>> | undefined, stale: boolean) {
    setErrors(res ? purchaseErrorsOf(tp, te, res, { shown: SHOWN }) : { ...NO_PURCHASE_ERRORS, form: te(stale ? "staleVersion" : "network") });
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    // made (a new supplier saved with a duplicate warning, M6): the form is done; another press would make a second supplier
    if (pending || !canManage || made) return;
    setDups([]);
    setSimilar([]);
    const fields: Record<string, string> = {};
    const days = parseTerms(terms);
    if (name.trim() === "") fields.name = t("field.name");
    if (/\s/.test(code.trim())) fields.code = t("field.code");
    if (phone.trim() !== "" && !/^[+0-9][0-9 ()+-]{3,29}$/.test(phone.trim())) fields.phone = t("field.phone");
    if (!days.ok) fields.payment_terms_days = t("field.terms");
    // M6: the server's rules first (private.supplier_identity_value), said on their field
    for (const [f, p] of Object.entries(supplierExtraProblems(extra, extraFields)) as [SupplierExtraField, string][]) {
      fields[f] = p === "checksum" ? t("field.ibanChecksum") : f === "email" ? t("field.email") : f === "bank_account_no" ? t("field.bankAccountNo")
        : f === "iban" ? t("field.iban") : t("field.text", { max: SUPPLIER_EXTRA_MAX[f] });
    }
    const credit = limit.trim() === "" ? null : parseAmountInput(limit);
    if (limit.trim() !== "" && (credit === null || credit.startsWith("-") || (credit.split(".")[1]?.length ?? 0) > (currency === "USD" ? 4 : 2) || credit.split(".")[0].length > 11)) fields.credit_limit = t("field.creditLimit");
    if (Object.keys(fields).length > 0) return setErrors({ ...NO_PURCHASE_ERRORS, fields });
    setErrors(NO_PURCHASE_ERRORS);
    setPending(true);
    let stale = false;
    const changed = supplierExtraPayload(extra, stored, extraFields);
    const body = {
      companyId, ...(supplier ? { id: supplier.id } : {}), name: name.trim(), code: code.trim() || (supplier ? supplier.code : null),
      phone: phone.trim() || null, address: address.trim() || null, notes: notes.trim() || null, paymentTermsDays: days.ok ? days.value : null,
      // the currency of a supplier with entries is fixed (IN_USE has_entries): sent only when it changes
      ...(!supplier || supplier.currency !== currency ? { currency } : {}),
      ...(kind !== (supplier?.supplierKind ?? "") ? { supplierKind: (kind || null) as SupplierKind | null } : {}),
      ...(country !== (supplier?.country ?? "") || (!supplier && kind) ? { country: country || null } : {}),
      ...(categoryId !== (supplier?.categoryId ?? "") ? { categoryId: categoryId || null } : {}),
      ...((credit === null) !== !supplier?.creditLimit || Number(credit) !== Number(supplier?.creditLimit ?? 0) ? { creditLimit: credit } : {}),
      // M6: only the fields that changed (a key not sent stays: another tab's change is kept, an unchanged number is warned of nothing)
      ...Object.fromEntries(Object.entries(changed).map(([f, v]) => [INPUT_KEY[f as SupplierExtraField], v])),
    };
    const res = await saveSupplierAction(supplier ? body : once.send(body)).catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    const named = !supplier && once.refused(res);
    if (res?.ok) {
      const found = supplierDuplicates(res.warnings), again = !supplier && replayed(res), like = similarFields(again, res.warnings);
      if (!supplier) created();
      const doc = { id: res.data.id, label: name.trim(), href: keepBranch(`/${companyId}/purchases/suppliers/${res.data.id}`) };
      // a duplicate number is said before leaving the page: the person decides whether the two are one supplier
      if (found.length + like.length > 0) {
        setPending(false);
        setDups(found);
        setSimilar(like);
        notify.saved(t("saved"), again, doc);
        if (!supplier) setMade(res.data.id);
        else refresh();
        return;
      }
      if (back) { notify.saved(t("savedReturning"), again, doc); router.push(back); return; }
      setPending(false);
      notify.saved(t("saved"), again, doc);
      if (!supplier) return router.push(carryBranch(`/${companyId}/purchases/suppliers/${res.data.id}`, window.location.search));
      refresh();
      return;
    }
    setPending(false);
    if (named) return;
    failed(res, stale);
  }

  async function setActive(active: boolean) {
    if (!supplier || pending) return;
    setConfirmStop(false);
    setErrors(NO_PURCHASE_ERRORS);
    setPending(true);
    let stale = false;
    const res = await (active ? saveSupplierAction({ companyId, id: supplier.id, isActive: true }) : deactivateSupplierAction({ companyId, supplierId: supplier.id }))
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    setPending(false);
    if (res?.ok) {
      if (active && back) { notify.success(t("reactivatedReturning")); router.push(back); return; }
      notify.success(active ? t("reactivated") : t("stopped"), back ? { link: { label: t("returnBack"), href: back } } : undefined);
      refresh();
    } else failed(res as Awaited<ReturnType<typeof saveSupplierAction>> | undefined, stale);
  }

  const extraInput = (f: SupplierExtraField, label: string, opts: { hint?: string; ltr?: boolean; type?: string; inputMode?: "email" | "text" } = {}) => (
    <TextInput label={label} value={extra[f]} onChange={(e) => { const v = e.target.value; setExtra((x) => ({ ...x, [f]: v })); }}
      maxLength={SUPPLIER_EXTRA_MAX[f] + 20} dir={opts.ltr ? "ltr" : undefined} type={opts.type} inputMode={opts.inputMode} autoComplete="off" hint={opts.hint}
      error={errors.fields[f]} data-testid={`supplier-${f}`} />
  );
  const changedOn = bank ? zonedDay(bank.changedAt, zone) : "";
  // who last entered or changed the bank data: their e-mail, else their role (the owner has no e-mail), as the approval dialogs name them
  const changedBy = bank ? memberName(bank.changedByName, bank.changedByRole, (r) => (roles.has(r) ? roles(r) : r)) : null;

  // saved with a number another supplier holds: the warning stays, with the way on
  const onward = made ? <Button variant="ghost" href={keepBranch(`/${companyId}/purchases/suppliers/${made}`)}>{t("openNew")}</Button>
    : back && !pending ? <Button variant="ghost" href={back}>{t("returnBack")}</Button> : undefined;

  return (
    <Form onSubmit={submit} gap="lg">
      {dups.length > 0 ? (
        <WarningAlert testId="supplier-duplicates" action={onward}>
          {dups.map((d) => (
            <span key={`${d.field}:${d.supplierId}`}>
              {t(d.field === "tax_number" ? "dupTax" : "dupCr", { name: d.supplierName, code: d.supplierCode })}{" "}
              <Link href={keepBranch(`/${companyId}/purchases/suppliers/${d.supplierId}`)}>{t("dupOpen")}</Link>{" "}
            </span>
          ))}
        </WarningAlert>
      ) : null}
      {similar.length > 0 ? <WarningAlert action={dups.length ? undefined : onward}>{similar.map((x) => t(x === "tax_number" ? "dupTaxSome" : "dupCrSome")).join(" ")}</WarningAlert> : null}
      <RecordedBefore answer={once.earlierOf()} open={(id) => `/${companyId}/purchases/suppliers/${id}`} />
      <ErrorAlert error={errors.form} refusal={errors.refusal} />
      {supplier && !supplier.isActive ? (
        <Alert tone="warning" action={canManage ? <Button disabled={pending || settling} onClick={() => void setActive(true)}>{t("reactivate")}</Button> : undefined}>{t("inactiveBanner")}</Alert>
      ) : null}
      {!canManage ? <Alert tone="info">{t("readOnly")}</Alert> : null}
      <Card>
        <Fieldset disabled={!canManage || pending || !!made}>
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
          <Row>
            <Select label={t("kind")} value={kind} onChange={(e) => { setKind(e.target.value); if (e.target.value === "local" && !country) setCountry("SD"); }} error={errors.fields.supplier_kind}
              options={[{ value: "", label: t("kindNone") }, { value: "local", label: t("kindLocal") }, { value: "imported", label: t("kindImported") }]} />
            <Select label={t("country")} value={country} onChange={(e) => setCountry(e.target.value)} error={errors.fields.country}
              options={[{ value: "", label: t("countryNone") }, ...countries]} />
          </Row>
          <Row>
            <Select label={t("category")} value={categoryId} onChange={(e) => setCategoryId(e.target.value)} error={errors.fields.category_id}
              options={[{ value: "", label: t("categoryNone") }, ...categories.filter((g) => g.isActive || g.id === categoryId).map((g) => ({ value: g.id, label: locale === "en" && g.nameEn ? g.nameEn : g.nameAr }))]} />
            {canManage ? <Button variant="ghost" href={keepBranch(withReturn(`/${companyId}/purchases/suppliers/categories`, keepBranch(withReturn(`/${companyId}/purchases/suppliers/${supplier?.id ?? "new"}`, back))))}>{t("categoriesManage")}</Button> : null}
          </Row>
          <TextInput label={`${t("creditLimit")} (${currency})`} value={limit} onChange={(e) => setLimit(e.target.value)} inputMode="decimal" dir="ltr" autoComplete="off"
            hint={t("creditLimitHint")} error={errors.fields.credit_limit} />
          <Textarea label={t("notes")} value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={1000} error={errors.fields.notes} />
        </Fieldset>
      </Card>
      <Card>
        <Fieldset disabled={!canManage || pending || !!made}>
          <Heading>{t("legalTitle")}</Heading>
          <Row>
            {extraInput("tax_number", t("taxNumber"), { ltr: true, hint: t("taxNumberHint") })}
            {extraInput("commercial_registration", t("commercialRegistration"), { ltr: true })}
          </Row>
          <Heading>{t("contactTitle")}</Heading>
          <Row>
            {extraInput("contact_name", t("contactName"))}
            {extraInput("email", t("email"), { ltr: true, type: "email", inputMode: "email" })}
          </Row>
        </Fieldset>
      </Card>
      {showsBank ? (
        <Card>
          <Fieldset disabled={!canManage || pending || !!made}>
            <Heading>{t("bankTitle")}</Heading>
            <Row>
              {extraInput("bank_name", t("bankName"), { hint: t("bankNameHint") })}
              {extraInput("bank_account_no", t("bankAccountNo"), { ltr: true, hint: t("bankAccountNoHint") })}
            </Row>
            {extraInput("iban", t("iban"), { ltr: true, hint: t("ibanHint") })}
            {bank ? (
              <Text variant="meta" testId={bank.firstEntry ? "supplier-bank-entered" : "supplier-bank-changed"}>
                {bank.firstEntry
                  ? (changedBy ? t("bankEnteredBy", { day: day(changedOn), who: changedBy }) : t("bankEntered", { day: day(changedOn) }))
                  : (changedBy ? t("bankChangedBy", { day: day(changedOn), who: changedBy }) : t("bankChanged", { day: day(changedOn) }))}
              </Text>
            ) : null}
            <Text variant="meta">{t("bankPrivate")}</Text>
          </Fieldset>
        </Card>
      ) : null}
      <Stack>
        {canManage && !made ? <Button variant="primary" type="submit" block pending={pending} pendingLabel={t("saving")}>{t("save")}</Button> : null}
        <Actions>
          {links?.quickBuy ? <Button variant="ghost" icon="cart" href={links.quickBuy}>{t("quickBuy")}</Button> : null}
          {links?.newOrder ? <Button variant="ghost" icon="clipboard" href={links.newOrder}>{t("newOrder")}</Button> : null}
          {links?.pay ? <Button variant="ghost" icon="cash" href={links.pay}>{t("pay")}</Button> : null}
          {links?.statement ? <Button variant="ghost" icon="book" href={links.statement}>{t("statement")}</Button> : null}
          {canManage && supplier?.isActive ? <Button variant="danger" disabled={pending || settling} onClick={() => setConfirmStop(true)}>{t("stop")}</Button> : null}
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
