"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { similarFields } from "@/lib/actions/similar";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect, useRef, useState } from "react";
import type { ChangeEvent, FormEvent } from "react";
import { Alert, ErrorAlert, FieldError } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { Checkbox, Fieldset, RadioGroup, Select, TextInput, Textarea } from "@/components/ui/inputs";
import { Actions, Row, Stack } from "@/components/ui/layout";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { withReturn } from "@/lib/nav/return-path";
import type { PartyCategory } from "@/types/party";
import type { Currency, CustomerDetail, CustomerType, DuplicateIdentity } from "@/types/sales";
import { deactivateCustomerAction, saveCustomerAction } from "../actions";
import { checkCustomerPhone, checkLegalText, customerChanges, duplicatesParam, duplicateWarnings, legalFieldsShown, parseCreditLimit, parseTermsDays, withoutDupParam } from "../customer-model";
import type { PhoneCheck } from "../customer-model";
import type { CustomerValues, LegalTextField } from "../customer-model";
import { DuplicateNotice } from "./DuplicateNotice";
import { customerErrorsOf } from "./customer-errors";
import type { CustomerErrors } from "./customer-errors";
import { carryBranch } from "@/lib/branch/current-branch";
import { useNotify } from "@/lib/hooks/useNotify";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";

type Branch = { id: string; name: string };
type PriceListOption = { id: string; name: string; isDefault: boolean; isActive: boolean };

const NO_ERRORS: CustomerErrors = { form: null, fields: {} };

function valuesOf(c: CustomerDetail): CustomerValues {
  return { name: c.name, code: c.code, phone: c.phone, address: c.address, currency: c.currency, creditLimit: c.creditLimit,
    paymentTermsDays: c.paymentTermsDays, priceListId: c.priceListId, branchIds: c.allBranches ? [] : c.branchIds, notes: c.notes,
    // M5: the type and legal data (the national ID only when it was read: a member who manages customers)
    customerType: c.customerType, taxNumber: c.taxNumber, commercialRegistration: c.commercialRegistration, contactName: c.contactName, email: c.email,
    ...(c.nationalId !== undefined ? { nationalId: c.nationalId } : {}),
    city: c.city, categoryId: c.categoryId, phone2: c.phone2, whatsapp: c.whatsapp, nameEn: c.nameEn, ...(c.passportNo !== undefined ? { passportNo: c.passportNo } : {}) };
}

/**
 * A customer's page (nav round N1): every field customer_upsert takes (name, code, phone, address, currency, credit limit, payment terms,
 * price list, branches, notes), «أوقف العميل» / «أعد تفعيل العميل», and links to the statement and to «حصّل من العميل». An edit sends only
 * what changed. The cash customer is protected as the server protects it (only its name, address and notes here; no phone, see
 * PhoneHint). A member limited to some branches cannot change the credit terms of a customer open to all branches (BRANCH_OUT_OF_SCOPE):
 * those fields are shown locked with the reason. `back` (a validated `return`): saving sends the user back there (principle 2).
 * M5: the type (individual / company; a new customer starts with `defaultType`, the company's) and the legal data of that type - a company's
 * tax number, commercial registration and contact person, an individual's national ID (only when `customer.nationalId` was read, i.e. for a
 * member who manages customers), the e-mail for both; a field of the other type that holds a value is shown too. Not for the cash customer.
 * A save whose tax number or registration another customer holds goes through, and says so (`duplicates`: carried to a new customer's page).
 */
function CustomerFormBody({ companyId, customer, priceLists, branches, canManage, memberAllBranches, back, focus, links, defaultType = "individual", duplicates = [], categories = [], cities = [] }: {
  companyId: string;
  customer: CustomerDetail | null;
  priceLists: PriceListOption[];
  /** the branches the member can see (active ones) */
  branches: Branch[];
  canManage: boolean;
  memberAllBranches: boolean;
  back: string | null;
  focus: "phone" | "whatsapp" | "creditLimit" | "branches" | null;
  links?: { statement?: string; collect?: string; newSale?: string };
  /** M5: the type a new customer starts with (the company's activity) */
  defaultType?: CustomerType;
  /** M5: the duplicate warnings of the save that created this customer (read back from the page's URL) */
  duplicates?: DuplicateIdentity[];
  /** T009: the customer categories (the stopped ones too: one stays shown on who has it) and the cities written before */
  categories?: PartyCategory[]; cities?: string[];
}) {
  const t = useTranslations("sales.customers");
  const tc = useTranslations("sales.customers.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const router = useRouter();
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const created = useFormCreated();
  const keepBranch = useKeepBranch();
  const locale = useLocale();
  const before = customer ? valuesOf(customer) : null;
  const isCash = !!customer?.isCash;
  // a limited member and a customer open to all branches: the credit terms, currency, price list and branches are not his to change
  const scopeLocked = !!customer && !memberAllBranches && customer.allBranches;
  const [name, setName] = useState(customer?.name ?? "");
  const [code, setCode] = useState(customer?.code ?? "");
  const [phone, setPhone] = useState(customer?.phone ?? "");
  const [phone2, setPhone2] = useState(customer?.phone2 ?? "");
  const [whatsapp, setWhatsapp] = useState(customer?.whatsapp ?? "");
  const [categoryId, setCategoryId] = useState(customer?.categoryId ?? "");
  const [address, setAddress] = useState(customer?.address ?? "");
  const [currency, setCurrency] = useState<Currency>(customer?.currency ?? "SDG");
  const [limit, setLimit] = useState(customer?.creditLimit ?? "");
  const [terms, setTerms] = useState(customer?.paymentTermsDays === null || customer?.paymentTermsDays === undefined ? "" : String(customer.paymentTermsDays));
  const [priceList, setPriceList] = useState(customer?.priceListId ?? "");
  const [allBranches, setAllBranches] = useState(customer ? customer.allBranches : true);
  const [branchIds, setBranchIds] = useState<string[]>(customer && !customer.allBranches ? customer.branchIds : []);
  const [notes, setNotes] = useState(customer?.notes ?? "");
  // M5: the type and the legal data
  const [customerType, setCustomerType] = useState<CustomerType>(customer?.customerType ?? defaultType);
  const [legal, setLegal] = useState<Record<LegalTextField, string>>({
    taxNumber: customer?.taxNumber ?? "", commercialRegistration: customer?.commercialRegistration ?? "", contactName: customer?.contactName ?? "",
    nationalId: customer?.nationalId ?? "", email: customer?.email ?? "",
    city: customer?.city ?? "", nameEn: customer?.nameEn ?? "", passportNo: customer?.passportNo ?? "",
  });
  const [dups, setDups] = useState<DuplicateIdentity[]>(duplicates);
  // the notice a create carried here in ?dup= is said once (wave-2 fix): this form keeps it in its state; the parameter leaves the address
  // after the first render, so a reload or a later edit's refresh no longer shows a stale notice
  useEffect(() => {
    const next = withoutDupParam(window.location.pathname, window.location.search);
    if (next !== null) router.replace(next, { scroll: false });
  }, [router]);
  const [errors, setErrors] = useErrorState<CustomerErrors>(NO_ERRORS);
  const once = useCreateOnce();
  const [pending, setPending] = useState(false);
  const phoneCheck = checkCustomerPhone(phone), phone2Check = checkCustomerPhone(phone2), whatsappCheck = checkCustomerPhone(whatsapp);
  const showBranches = !isCash && branches.length > 1;
  // M5: the legal fields of the chosen type, any other that held a value when the page was read (nothing stored is hidden) and any other the
  // user has typed in (fix round 1, I3: switching the type never drops a typed value unseen; it stays shown, and is sent, until cleared); the
  // national ID only when it was read (customer_national_id: a member who manages customers; a new customer's is typed by such a member)
  const nidReadable = !customer || customer.nationalId !== undefined;
  const legalShown = isCash ? [] : legalFieldsShown(customerType, { taxNumber: customer?.taxNumber, commercialRegistration: customer?.commercialRegistration,
    contactName: customer?.contactName, nationalId: customer?.nationalId, passportNo: customer?.passportNo }, legal).filter((f) => (f !== "nationalId" && f !== "passportNo") || nidReadable);
  const shown = ["name", "code", "address", "notes", ...(isCash ? [] : ["phone", "currency", "creditLimit", "paymentTermsDays", "priceListId", "customerType", "email", "phone2", "whatsapp", "city", "nameEn", "categoryId", ...legalShown]),
    ...(showBranches ? ["branchIds"] : [])];
  // sent here to fix one field (the invoice's «أضف رقم الهاتف», a credit refusal's «عدّل حد الائتمان»): the cursor starts in it
  const phoneRef = useRef<HTMLInputElement>(null);
  const whatsappRef = useRef<HTMLInputElement>(null);
  const limitRef = useRef<HTMLInputElement>(null);
  const branchesRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (focus === "branches") {
      // the sale's «customer not open to this branch»: the branches card, its first switch focused
      branchesRef.current?.scrollIntoView({ block: "center" });
      branchesRef.current?.querySelector<HTMLInputElement>("input")?.focus();
      return;
    }
    (focus === "phone" ? phoneRef : focus === "whatsapp" ? whatsappRef : focus === "creditLimit" ? limitRef : null)?.current?.focus();
  }, [focus]);
  const [confirmStop, setConfirmStop] = useState(false);

  function fail(res: ActionResult<unknown> | undefined, stale: boolean) {
    // a refusal of a field this screen does not show is said in the banner, never dropped (review M1)
    setErrors(res ? customerErrorsOf(tc, te, res, shown) : { form: te(stale ? "staleVersion" : "network"), fields: {} });
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pending || !canManage) return;
    const fields: Record<string, string> = {};
    const lim = parseCreditLimit(limit, currency);
    const days = parseTermsDays(terms);
    if (name.trim() === "") fields.name = tc("field.name");
    if (/\s/.test(code.trim())) fields.code = tc("field.code");
    // the cash customer has no phone field: its stored phone never takes part in a save (review M2)
    if (!isCash && phoneCheck.kind === "invalid") fields.phone = tc("field.phone");
    if (showBranches && !allBranches && branchIds.length === 0) fields.branchIds = t("branchesNone");
    if (!lim.ok) fields.creditLimit = tc("field.creditLimit");
    if (!days.ok) fields.paymentTermsDays = tc("field.paymentTermsDays");
    // M5: each legal field the form shows (and the e-mail), cleaned as the server takes it; a field not shown is not sent
    const legalOut: Partial<Record<LegalTextField, string | null>> = {};
    if (!isCash) {
      for (const f of [...legalShown, "email", "city", "nameEn"] as LegalTextField[]) {
        const v = checkLegalText(f, legal[f]);
        if (v.ok) legalOut[f] = v.value;
        else fields[f] = tc(`field.${f}`);
      }
    }
    if (!isCash && phone2Check.kind === "invalid") fields.phone2 = tc("field.phone2");
    if (!isCash && whatsappCheck.kind === "invalid") fields.whatsapp = tc("field.whatsapp");
    if (Object.keys(fields).length > 0) return setErrors({ form: null, fields });
    const after: CustomerValues = {
      name: name.trim(), code: code.trim(), phone: isCash ? before?.phone ?? null : phoneCheck.value, address: address.trim() || null, currency,
      creditLimit: lim.ok ? lim.value : null, paymentTermsDays: days.ok ? days.value : null, priceListId: priceList || null,
      branchIds: allBranches ? [] : branchIds, notes: notes.trim() || null,
      ...(isCash ? {} : { customerType, ...legalOut, phone2: phone2Check.value, whatsapp: whatsappCheck.value, categoryId: categoryId || null }),
    };
    const changes = customerChanges(before, after);
    if (customer && Object.keys(changes).length === 0) {
      if (back) return router.push(back);
      return void notify.success(t("saved"));
    }
    setErrors(NO_ERRORS);
    setPending(true);
    let stale = false;
    const res = await saveCustomerAction(customer ? { companyId, id: customer.id, ...changes } : once.send({ companyId, ...changes }))
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    const named = !customer && once.refused(res);
    if (res?.ok) {
      if (!customer) created(); // a new customer exists: «عميل جديد» opens empty next time (T7-F); an edit is not a create
      const found = duplicateWarnings(res.warnings), again = !customer && replayed(res), similar = similarFields(again, res.warnings);
      setDups(found);
      const doc = { id: res.data.id, label: name.trim(), href: keepBranch(`/${companyId}/sales/customers/${res.data.id}`) };
      // M5: a save another customer shares a number with is said before going anywhere: a new customer's page carries it, an edit stays
      if (back && found.length === 0 && similar.length === 0) {
        notify.saved(t("savedReturning"), again, doc);
        router.push(back);
        return;
      }
      // a new customer: the button stays pending while the page changes (a second press then is another customer: this
      // one is settled; T7-F fix 1). FreshForm opens the form empty on the next visit.
      notify.saved(t("saved"), again, doc);
      notify.warnings(similar.map((x) => t(x === "tax_number" ? "dup.someTax" : "dup.someCr")), doc, { op: "similar" });
      if (!customer) {
        return router.push(carryBranch(withReturn(`/${companyId}/sales/customers/${res.data.id}`, back, found.length ? { dup: duplicatesParam(found) } : {}), window.location.search));
      }
      setPending(false);
      refresh();
      return;
    }
    setPending(false);
    if (named) return;
    fail(res, stale);
  }

  async function setActive(active: boolean) {
    if (!customer || pending) return;
    setConfirmStop(false);
    setErrors(NO_ERRORS);
    setPending(true);
    let stale = false;
    const res = await (active ? saveCustomerAction({ companyId, id: customer.id, isActive: true }) : deactivateCustomerAction({ companyId, customerId: customer.id }))
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    setPending(false);
    if (res?.ok) {
      notify.success(active ? t("reactivated") : t("stopped"), back ? { link: { label: t("returnBack"), href: back } } : undefined);
      refresh();
    } else fail(res, stale);
  }

  // each of his numbers: how it will be saved, as it is typed; that it is no number, on leaving the field (gone once it is typed in again)
  const numberHint = (check: PhoneCheck, typed: string, other?: string) => (check.value !== null && check.value !== typed.trim() ? t("phoneSaved", { phone: check.value }) : other);
  const numberField = (field: "phone" | "phone2" | "whatsapp", check: PhoneCheck, set: (v: string) => void) => {
    const say = (text: string | undefined) => setErrors((e) => ({ ...e, fields: { ...Object.fromEntries(Object.entries(e.fields).filter(([k]) => k !== field)), ...(text ? { [field]: text } : {}) } }));
    return { type: "tel", inputMode: "tel", dir: "ltr", autoComplete: "off", maxLength: 40, error: errors.fields[field],
      onChange: (e: ChangeEvent<HTMLInputElement>) => { set(e.target.value); if (errors.fields[field]) say(undefined); },
      onBlur: () => { if (check.kind === "invalid") say(tc(`field.${field}`)); } } as const;
  };
  const toggleBranch = (id: string, on: boolean) => setBranchIds((ids) => (on ? [...ids, id] : ids.filter((x) => x !== id)));

  return (
    <Form onSubmit={submit} gap="lg">
      <RecordedBefore answer={once.earlierOf()} open={(id) => `/${companyId}/sales/customers/${id}`} />
      <ErrorAlert error={errors.form} />
      {customer && !customer.isActive ? <Alert tone="warning">{t("inactiveBanner")}</Alert> : null}
      {!canManage ? <Alert tone="info">{t("readOnly")}</Alert> : null}
      {isCash ? <Alert tone="info">{t("cashNote")}</Alert> : null}
      {dups.length ? <DuplicateNotice companyId={companyId} duplicates={dups} /> : null}
      <Card>
        <Fieldset disabled={!canManage || pending}>
          <Row>
            <TextInput label={t("name")} value={name} onChange={(e) => setName(e.target.value)} maxLength={200} required autoComplete="off" error={errors.fields.name} />
            <TextInput label={t("code")} value={code} onChange={(e) => setCode(e.target.value)} maxLength={30} dir="ltr" autoComplete="off" readOnly={isCash}
              hint={customer ? undefined : t("codeHint")} error={errors.fields.code} />
          </Row>
          {!isCash ? (
            <TextInput label={t("phone")} value={phone} {...numberField("phone", phoneCheck, setPhone)} ref={phoneRef} hint={numberHint(phoneCheck, phone, t("phoneHint"))} />
          ) : null}
          {!isCash ? (
            <Row>
              <TextInput label={t("whatsapp")} value={whatsapp} {...numberField("whatsapp", whatsappCheck, setWhatsapp)} ref={whatsappRef} hint={numberHint(whatsappCheck, whatsapp, t("whatsappHint"))} />
              <TextInput label={t("phone2")} value={phone2} {...numberField("phone2", phone2Check, setPhone2)} hint={numberHint(phone2Check, phone2)} />
            </Row>
          ) : null}
          {!isCash ? (
            <TextInput label={t("city")} value={legal.city} onChange={(e) => setLegal((l) => ({ ...l, city: e.target.value }))} maxLength={100} autoComplete="off"
              suggestions={cities} error={errors.fields.city} />
          ) : null}
          <TextInput label={t("address")} value={address} onChange={(e) => setAddress(e.target.value)} maxLength={500} autoComplete="off" error={errors.fields.address} />
          {!isCash ? (
            <TextInput label={t("nameEn")} value={legal.nameEn} onChange={(e) => setLegal((l) => ({ ...l, nameEn: e.target.value }))} maxLength={200} dir="ltr" autoComplete="off"
              hint={t("nameEnHint")} error={errors.fields.nameEn} />
          ) : null}
          {!isCash ? (
            <Row>
              <Select label={t("category")} value={categoryId} onChange={(e) => setCategoryId(e.target.value)} error={errors.fields.categoryId}
                options={[{ value: "", label: t("categoryNone") }, ...categories.filter((g) => g.isActive || g.id === categoryId).map((g) => ({ value: g.id, label: locale === "en" && g.nameEn ? g.nameEn : g.nameAr }))]} />
              {canManage ? <Button variant="ghost" href={keepBranch(withReturn(`/${companyId}/sales/customers/categories`, keepBranch(withReturn(`/${companyId}/sales/customers/${customer?.id ?? "new"}`, back))))}>{t("categoriesManage")}</Button> : null}
            </Row>
          ) : null}
        </Fieldset>
      </Card>
      {!isCash ? (
        <Card>
          <Fieldset disabled={!canManage || pending}>
            <Heading>{t("legal")}</Heading>
            <Text variant="meta">{t("legalHint")}</Text>
            <RadioGroup legend={t("type")} name="customer-type" value={customerType} onChange={(v) => setCustomerType(v as CustomerType)}
              errors={[errors.fields.customerType]}
              options={[{ value: "individual", label: t("typeIndividual") }, { value: "company", label: t("typeCompany") }]} />
            {legalShown.includes("taxNumber") || legalShown.includes("commercialRegistration") ? (
              <Row>
                {legalShown.includes("taxNumber") ? (
                  <TextInput label={t("taxNumber")} value={legal.taxNumber} onChange={(e) => setLegal((l) => ({ ...l, taxNumber: e.target.value }))}
                    maxLength={80} dir="ltr" autoComplete="off" error={errors.fields.taxNumber} />
                ) : null}
                {legalShown.includes("commercialRegistration") ? (
                  <TextInput label={t("commercialRegistration")} value={legal.commercialRegistration}
                    onChange={(e) => setLegal((l) => ({ ...l, commercialRegistration: e.target.value }))}
                    maxLength={120} dir="ltr" autoComplete="off" error={errors.fields.commercialRegistration} />
                ) : null}
              </Row>
            ) : null}
            {legalShown.includes("contactName") ? (
              <TextInput label={t("contactName")} value={legal.contactName} onChange={(e) => setLegal((l) => ({ ...l, contactName: e.target.value }))}
                maxLength={200} autoComplete="off" error={errors.fields.contactName} />
            ) : null}
            {legalShown.includes("nationalId") ? (
              <TextInput label={t("nationalId")} value={legal.nationalId} onChange={(e) => setLegal((l) => ({ ...l, nationalId: e.target.value }))}
                maxLength={80} dir="ltr" autoComplete="off" hint={t("nationalIdHint")} error={errors.fields.nationalId} />
            ) : null}
            {legalShown.includes("passportNo") ? (
              <TextInput label={t("passportNo")} value={legal.passportNo} onChange={(e) => setLegal((l) => ({ ...l, passportNo: e.target.value }))}
                maxLength={80} dir="ltr" autoComplete="off" hint={t("nationalIdHint")} error={errors.fields.passportNo} />
            ) : null}
            <TextInput label={t("email")} value={legal.email} onChange={(e) => setLegal((l) => ({ ...l, email: e.target.value }))} type="email"
              inputMode="email" dir="ltr" maxLength={254} autoComplete="off" error={errors.fields.email} />
          </Fieldset>
        </Card>
      ) : null}
      {!isCash ? (
        <Card>
          <Fieldset disabled={!canManage || pending}>
            {scopeLocked && canManage ? <Text variant="meta">{t("creditScope")}</Text> : null}
            <Row>
              <Select label={t("currency")} value={currency} onChange={(e) => setCurrency(e.target.value as Currency)} disabled={scopeLocked}
                hint={customer ? t("currencyFixed") : undefined} error={errors.fields.currency}
                options={[{ value: "SDG", label: t("currencySDG") }, { value: "USD", label: t("currencyUSD") }]} />
              <TextInput label={`${t("creditLimit")} (${currency})`} value={limit} onChange={(e) => setLimit(e.target.value)} inputMode="decimal" dir="ltr"
                autoComplete="off" disabled={scopeLocked} ref={limitRef} hint={t("creditLimitHint")} error={errors.fields.creditLimit} />
              <TextInput label={t("terms")} value={terms} onChange={(e) => setTerms(e.target.value)} inputMode="numeric" dir="ltr" autoComplete="off"
                disabled={scopeLocked} hint={t("termsHint")} error={errors.fields.paymentTermsDays} />
            </Row>
            <SearchSelect label={t("priceList")} messages={ui.select} value={priceList} onChange={setPriceList} disabled={scopeLocked} error={errors.fields.priceListId}
              options={[{ value: "", label: t("priceListDefault") },
                ...priceLists.filter((l) => l.isActive || l.id === priceList).map((l) => ({ value: l.id, label: l.name }))]} />
          </Fieldset>
        </Card>
      ) : null}
      {showBranches ? (
        <Card>
          <div ref={branchesRef}>
          <Fieldset disabled={!canManage || pending || scopeLocked}>
            <Heading>{t("branches")}</Heading>
            <Text variant="meta">{t("branchesHint")}</Text>
            {/* a member limited to some branches: «all» means all HIS branches for a new customer (decision C of the RPC) */}
            <Checkbox label={memberAllBranches || customer ? t("branchesAll") : t("branchesMine")} checked={allBranches} onChange={(e) => setAllBranches(e.target.checked)} />
            {!allBranches ? branches.map((b) => (
              <Checkbox key={b.id} label={b.name} checked={branchIds.includes(b.id)} onChange={(e) => toggleBranch(b.id, e.target.checked)} />
            )) : null}
            <FieldError>{errors.fields.branchIds}</FieldError>
          </Fieldset>
          </div>
        </Card>
      ) : null}
      <Card>
        <Fieldset disabled={!canManage || pending}>
          <Textarea label={t("notes")} value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={1000} error={errors.fields.notes} />
        </Fieldset>
      </Card>
      <Stack>
        {canManage ? <Button variant="primary" type="submit" block pending={pending} pendingLabel={t("saving")}>{t("save")}</Button> : null}
        <Actions>
          {links?.statement ? <Button variant="ghost" icon="book" href={links.statement}>{t("statement")}</Button> : null}
          {links?.collect ? <Button variant="ghost" icon="cash" href={links.collect}>{t("collect")}</Button> : null}
          {links?.newSale ? <Button variant="ghost" icon="plus" href={links.newSale}>{t("newSale")}</Button> : null}
          {canManage && customer && !isCash ? (
            customer.isActive
              ? <Button variant="danger" disabled={pending || settling} onClick={() => setConfirmStop(true)}>{t("stop")}</Button>
              : <Button disabled={pending || settling} onClick={() => void setActive(true)}>{t("reactivate")}</Button>
          ) : null}
          {back ? <Button variant="ghost" href={back}>{c("back")}</Button> : null}
        </Actions>
      </Stack>
      {/* stopping asks once more (review M7): the customer can no longer be sold to */}
      <ConfirmDialog open={confirmStop} title={t("stop")} tone="warning" onClose={() => setConfirmStop(false)} onConfirm={() => void setActive(false)} confirmLabel={t("stopConfirm")} cancelLabel={c("cancel")}>
        <Text>{t("stopWarning")}</Text>
      </ConfirmDialog>
    </Form>
  );
}

/** CustomerForm that opens empty on the next visit after a successful create (FreshForm, T007 T7-F). Editing a customer, or a refused save, keeps the form as it is. */
export function CustomerForm(props: Parameters<typeof CustomerFormBody>[0]) {
  return <FreshForm><CustomerFormBody {...props} /></FreshForm>;
}
