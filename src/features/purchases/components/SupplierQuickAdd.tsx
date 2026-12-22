"use client";

import { useRouter } from "next/navigation";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import type { CreateOnce } from "@/lib/hooks/useCreateOnce";
import { useTranslations } from "next-intl";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { FormDialog } from "@/components/ui/dialogs";
import { Select, TextInput } from "@/components/ui/inputs";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { SupplierRow } from "@/types/purchases";
import { findSupplierAction, saveSupplierAction } from "../actions";
import { NO_PURCHASE_ERRORS, purchaseErrorsOf } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";

/**
 * «مورد جديد» inside a purchase screen (PRD 05 §2): name, phone and currency are enough to buy; the rest is on his card later. Only for
 * purchases.suppliers.manage (the caller shows «من يستطيع» instead). The new supplier is handed back and chosen at once.
 */
export function SupplierQuickAdd({ companyId, once, suppliers, open, onClose, onAdded }: {
  /** the form's: this dialog is made anew at each opening, what a lost answer left is not forgotten */
  companyId: string; once: CreateOnce;
  /** those the form lists: one of the same name there is not the one a lost press made */
  suppliers: readonly { id: string; name: string }[]; open: boolean; onClose: () => void; onAdded: (s: SupplierRow) => void;
}) {
  const t = useTranslations("purchases.suppliers");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const [name, setName] = useState("");
  const [phone, setPhone] = useState("");
  const [currency, setCurrency] = useState<"SDG" | "USD">("SDG");
  const [pending, setPending] = useState(false);
  const router = useRouter();
  const [errors, setErrors] = useState<PurchaseErrors>(NO_PURCHASE_ERRORS);
  const lost = useRef(false);

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pending) return;
    if (name.trim() === "") return setErrors({ ...NO_PURCHASE_ERRORS, fields: { name: t("field.name") } });
    if (phone.trim() !== "" && !/^[+0-9][0-9 ()+-]{3,29}$/.test(phone.trim())) return setErrors({ ...NO_PURCHASE_ERRORS, fields: { phone: t("field.phone") } });
    setPending(true);
    setErrors(NO_PURCHASE_ERRORS);
    // the last press's answer was lost (M-5; supplier_upsert takes no request id): the supplier it made, if any, is chosen, not made twice
    if (lost.current) {
      const found = await findSupplierAction({ companyId, name: name.trim(), phone: phone.trim() || null }).catch(() => null);
      if (found?.ok && found.data) {
        lost.current = false;
        setPending(false);
        onAdded(found.data);
        setName(""); setPhone(""); setCurrency("SDG");
        return;
      }
    }
    let stale = false;
    const res = await saveSupplierAction(once.send(name, { companyId, name: name.trim(), phone: phone.trim() || null, currency }, { list: suppliers }))
      .catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    setPending(false);
    lost.current = !res;
    const named = once.refused(res);
    if (res?.ok) {
      onAdded({ id: res.data.id, code: res.data.code, name: name.trim(), phone: phone.trim() || null, address: null, currency, paymentTermsDays: null, notes: null, isActive: true,
        taxNumber: null, commercialRegistration: null, contactName: null, email: null });
      setName(""); setPhone(""); setCurrency("SDG");
      return;
    }
    // changed since the press that made him: named, and the suppliers read again show him
    if (named) { router.refresh(); return; }
    setErrors(res ? purchaseErrorsOf(tp, te, res, { shown: ["name", "phone", "currency"] }) : { ...NO_PURCHASE_ERRORS, form: te(stale ? "staleVersion" : "network") });
  }

  return (
    <FormDialog open={open} title={t("quickTitle")} description={t("quickIntro")} onClose={onClose} onSubmit={submit} pending={pending}
      error={errors.form} refusal={errors.refusal} submitLabel={t("quickSave")} cancelLabel={c("cancel")}>
      <RecordedBefore answer={once.earlierOf()} />
      <TextInput label={t("name")} value={name} onChange={(e) => setName(e.target.value)} maxLength={200} required autoComplete="off" error={errors.fields.name} />
      <TextInput label={t("phone")} value={phone} onChange={(e) => setPhone(e.target.value)} type="tel" inputMode="tel" dir="ltr" autoComplete="off" maxLength={30}
        hint={t("phoneHint")} error={errors.fields.phone} />
      <Select label={t("currency")} value={currency} onChange={(e) => setCurrency(e.target.value as "SDG" | "USD")} error={errors.fields.currency}
        options={[{ value: "SDG", label: t("currencySDG") }, { value: "USD", label: t("currencyUSD") }]} />
    </FormDialog>
  );
}
