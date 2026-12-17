"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { Checkbox, Fieldset, Select, TextInput, Textarea } from "@/components/ui/inputs";
import { Actions, Row, Stack } from "@/components/ui/layout";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Heading, Text } from "@/components/ui/text";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { Currency, CustomerDetail } from "@/types/sales";
import { deactivateCustomerAction, saveCustomerAction } from "../actions";
import { checkCustomerPhone, customerChanges, parseCreditLimit, parseTermsDays } from "../customer-model";
import type { CustomerValues } from "../customer-model";
import { customerErrorsOf } from "./customer-errors";
import type { CustomerErrors } from "./customer-errors";

type Branch = { id: string; name: string };
type PriceListOption = { id: string; name: string; isDefault: boolean; isActive: boolean };

const NO_ERRORS: CustomerErrors = { form: null, fields: {} };

function valuesOf(c: CustomerDetail): CustomerValues {
  return { name: c.name, code: c.code, phone: c.phone, address: c.address, currency: c.currency, creditLimit: c.creditLimit,
    paymentTermsDays: c.paymentTermsDays, priceListId: c.priceListId, branchIds: c.allBranches ? [] : c.branchIds, notes: c.notes };
}

/**
 * A customer's page (nav round N1): every field customer_upsert takes (name, code, phone, address, currency, credit limit, payment terms,
 * price list, branches, notes), «أوقف العميل» / «أعد تفعيل العميل», and links to the statement and to «حصّل من العميل». An edit sends only
 * what changed. The cash customer is protected as the server protects it (only its name, address and notes here; no phone, see
 * PhoneHint). A member limited to some branches cannot change the credit terms of a customer open to all branches (BRANCH_OUT_OF_SCOPE):
 * those fields are shown locked with the reason. `back` (a validated `return`): saving sends the user back there (principle 2).
 */
export function CustomerForm({ companyId, customer, priceLists, branches, canManage, memberAllBranches, back, focus, links }: {
  companyId: string;
  customer: CustomerDetail | null;
  priceLists: PriceListOption[];
  /** the branches the member can see (active ones) */
  branches: Branch[];
  canManage: boolean;
  memberAllBranches: boolean;
  back: string | null;
  focus: "phone" | "creditLimit" | "branches" | null;
  links?: { statement?: string; collect?: string; newSale?: string };
}) {
  const t = useTranslations("sales.customers");
  const tc = useTranslations("sales.customers.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const router = useRouter();
  const before = customer ? valuesOf(customer) : null;
  const isCash = !!customer?.isCash;
  // a limited member and a customer open to all branches: the credit terms, currency, price list and branches are not his to change
  const scopeLocked = !!customer && !memberAllBranches && customer.allBranches;
  const [name, setName] = useState(customer?.name ?? "");
  const [code, setCode] = useState(customer?.code ?? "");
  const [phone, setPhone] = useState(customer?.phone ?? "");
  const [address, setAddress] = useState(customer?.address ?? "");
  const [currency, setCurrency] = useState<Currency>(customer?.currency ?? "SDG");
  const [limit, setLimit] = useState(customer?.creditLimit ?? "");
  const [terms, setTerms] = useState(customer?.paymentTermsDays === null || customer?.paymentTermsDays === undefined ? "" : String(customer.paymentTermsDays));
  const [priceList, setPriceList] = useState(customer?.priceListId ?? "");
  const [allBranches, setAllBranches] = useState(customer ? customer.allBranches : true);
  const [branchIds, setBranchIds] = useState<string[]>(customer && !customer.allBranches ? customer.branchIds : []);
  const [notes, setNotes] = useState(customer?.notes ?? "");
  const [errors, setErrors] = useState<CustomerErrors>(NO_ERRORS);
  const [notice, setNotice] = useState<string | null>(null);
  const [pending, setPending] = useState(false);
  const phoneCheck = checkCustomerPhone(phone);
  const showBranches = !isCash && branches.length > 1;
  const shown = ["name", "code", "address", "notes", ...(isCash ? [] : ["phone", "currency", "creditLimit", "paymentTermsDays", "priceListId"]), ...(showBranches ? ["branchIds"] : [])];
  // sent here to fix one field (the invoice's «أضف رقم الهاتف», a credit refusal's «عدّل حد الائتمان»): the cursor starts in it
  const phoneRef = useRef<HTMLInputElement>(null);
  const limitRef = useRef<HTMLInputElement>(null);
  const branchesRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (focus === "branches") {
      // the sale's «customer not open to this branch»: the branches card, its first switch focused
      branchesRef.current?.scrollIntoView({ block: "center" });
      branchesRef.current?.querySelector<HTMLInputElement>("input")?.focus();
      return;
    }
    (focus === "phone" ? phoneRef : focus === "creditLimit" ? limitRef : null)?.current?.focus();
  }, [focus]);
  const [confirmStop, setConfirmStop] = useState(false);

  function fail(res: ActionResult<unknown> | undefined, stale: boolean) {
    // a refusal of a field this screen does not show is said in the banner, never dropped (review M1)
    setErrors(res ? customerErrorsOf(tc, te, res, shown) : { form: te(stale ? "staleVersion" : "network"), fields: {} });
  }

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pending || !canManage) return;
    setNotice(null);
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
    if (Object.keys(fields).length > 0) return setErrors({ form: null, fields });
    const after: CustomerValues = {
      name: name.trim(), code: code.trim(), phone: isCash ? before?.phone ?? null : phoneCheck.value, address: address.trim() || null, currency,
      creditLimit: lim.ok ? lim.value : null, paymentTermsDays: days.ok ? days.value : null, priceListId: priceList || null,
      branchIds: allBranches ? [] : branchIds, notes: notes.trim() || null,
    };
    const changes = customerChanges(before, after);
    if (customer && Object.keys(changes).length === 0) {
      if (back) return router.push(back);
      return setNotice(t("saved"));
    }
    setErrors(NO_ERRORS);
    setPending(true);
    let stale = false;
    const res = await saveCustomerAction({ companyId, ...(customer ? { id: customer.id } : {}), ...changes })
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    if (res?.ok) {
      if (back) {
        setNotice(t("savedReturning"));
        router.push(back);
        return;
      }
      setPending(false);
      if (!customer) return router.push(`/${companyId}/sales/customers/${res.data.id}?saved=1`);
      setNotice(t("saved"));
      router.refresh();
      return;
    }
    setPending(false);
    fail(res, stale);
  }

  async function setActive(active: boolean) {
    if (!customer || pending) return;
    // stopping asks once more (review M7): the customer can no longer be sold to
    if (!active && !confirmStop) return setConfirmStop(true);
    setConfirmStop(false);
    setNotice(null);
    setErrors(NO_ERRORS);
    setPending(true);
    let stale = false;
    const res = await (active ? saveCustomerAction({ companyId, id: customer.id, isActive: true }) : deactivateCustomerAction({ companyId, customerId: customer.id }))
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    setPending(false);
    if (res?.ok) {
      setNotice(active ? t("reactivated") : t("stopped"));
      router.refresh();
    } else fail(res, stale);
  }

  const phoneHint = phoneCheck.value !== null && phoneCheck.value !== phone.trim() ? t("phoneSaved", { phone: phoneCheck.value }) : t("phoneHint");
  const toggleBranch = (id: string, on: boolean) => setBranchIds((ids) => (on ? [...ids, id] : ids.filter((x) => x !== id)));

  return (
    <Form onSubmit={submit} gap="lg">
      {notice ? <Alert tone="success" action={back && !pending ? <Button variant="ghost" href={back}>{t("returnBack")}</Button> : undefined}>{notice}</Alert> : null}
      {errors.form ? <Alert tone="error">{errors.form}</Alert> : null}
      {customer && !customer.isActive ? <Alert tone="warning">{t("inactiveBanner")}</Alert> : null}
      {confirmStop ? <Alert tone="warning">{t("stopWarning")}</Alert> : null}
      {!canManage ? <Alert tone="info">{t("readOnly")}</Alert> : null}
      {isCash ? <Alert tone="info">{t("cashNote")}</Alert> : null}
      <Card>
        <Fieldset disabled={!canManage || pending}>
          <Row>
            <TextInput label={t("name")} value={name} onChange={(e) => setName(e.target.value)} maxLength={200} required autoComplete="off" error={errors.fields.name} />
            <TextInput label={t("code")} value={code} onChange={(e) => setCode(e.target.value)} maxLength={30} dir="ltr" autoComplete="off" readOnly={isCash}
              hint={customer ? undefined : t("codeHint")} error={errors.fields.code} />
          </Row>
          {!isCash ? (
            <TextInput label={t("phone")} value={phone} onChange={(e) => setPhone(e.target.value)} type="tel" inputMode="tel" dir="ltr" autoComplete="off"
              maxLength={40} ref={phoneRef} hint={phoneHint} error={errors.fields.phone} />
          ) : null}
          <TextInput label={t("address")} value={address} onChange={(e) => setAddress(e.target.value)} maxLength={500} autoComplete="off" error={errors.fields.address} />
        </Fieldset>
      </Card>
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
            {errors.fields.branchIds ? <Alert tone="error">{errors.fields.branchIds}</Alert> : null}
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
              ? <Button variant="danger" disabled={pending} onClick={() => void setActive(false)}>{confirmStop ? t("stopConfirm") : t("stop")}</Button>
              : <Button disabled={pending} onClick={() => void setActive(true)}>{t("reactivate")}</Button>
          ) : null}
          {back ? <Button variant="ghost" href={back}>{c("back")}</Button> : null}
        </Actions>
      </Stack>
    </Form>
  );
}
