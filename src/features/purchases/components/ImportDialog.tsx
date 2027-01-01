"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import type { FormEvent } from "react";
import { FormDialog } from "@/components/ui/dialogs";
import { Checkbox, Select, TextInput } from "@/components/ui/inputs";
import { Text } from "@/components/ui/text";
import { errorMessage } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { ImportOf } from "@/types/purchases";
import { setImportAction } from "../actions";

/** «بيانات الاستيراد»: the tick and the three fields, on a draft and after the post. Nothing of it moves money; saving the same twice is the same. */
export function ImportDialog({ companyId, invoiceId, now, open, onClose, onAfresh, onDone }: { companyId: string; invoiceId: string; now: ImportOf; open: boolean; onClose: () => void; /** the next window starts from what is saved */ onAfresh: () => void; onDone: () => void }) {
  const t = useTranslations("purchases.import4a");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const notify = useNotify();
  const [form, setForm] = useState({ isImport: now.isImport, incoterm: now.incoterm ?? "", billOfLading: now.billOfLading ?? "", customsNo: now.customsNo ?? "" });
  const [pending, setPending] = useState(false);
  const [error, setError] = useErrorState<{ text: string; refusal: ActionResult<unknown> | null } | null>(null);
  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pending) return;
    setPending(true);
    setError(null);
    let stale = false;
    const res = await setImportAction({ companyId, invoiceId, isImport: form.isImport, ...(form.isImport ? { ...(form.incoterm ? { incoterm: form.incoterm as "FOB" } : {}), billOfLading: form.billOfLading, customsNo: form.customsNo } : {}) })
      .catch((x: unknown) => { stale = isStaleActionError(x); return undefined; });
    setPending(false);
    if (res?.ok) { notify.success(t("saved"), { doc: ofThisPage(invoiceId, t("title")), testId: "import-saved" }); onAfresh(); return onDone(); }
    const code = res && !res.ok ? (res.detail as { errors?: { code: string }[] } | undefined)?.errors?.map((x) => x.code).find((x) => t.has(`errors.${x}`)) : undefined;
    setError({ text: code ? t(`errors.${code}`) : res ? errorMessage(te, res) ?? te("UNKNOWN") : te(stale ? "staleVersion" : "network"), refusal: res ?? null });
  }
  return (
    <FormDialog open={open} title={t("title")} onClose={onClose} onSubmit={(e) => void submit(e)} pending={pending} stall={{ message: ui.stalled }} error={error?.text} refusal={error?.refusal} submitLabel={t("save")} cancelLabel={t("back")}>
      <Checkbox label={t("isImport")} checked={form.isImport} onChange={(e) => setForm({ ...form, isImport: e.target.checked })} />
      {form.isImport ? (
        <>
          <Select label={t("incoterm")} value={form.incoterm} onChange={(e) => setForm({ ...form, incoterm: e.target.value })} options={[{ value: "", label: t("none") }, ...["EXW", "FOB", "CIF"].map((x) => ({ value: x, label: x }))]} />
          <TextInput label={t("billOfLading")} value={form.billOfLading} maxLength={60} dir="ltr" onChange={(e) => setForm({ ...form, billOfLading: e.target.value })} />
          <TextInput label={t("customsNo")} value={form.customsNo} maxLength={60} dir="ltr" hint={t("customsHint")} onChange={(e) => setForm({ ...form, customsNo: e.target.value })} />
        </>
      ) : now.isImport ? <Text variant="meta">{t("offHint")}</Text> : null}
    </FormDialog>
  );
}
