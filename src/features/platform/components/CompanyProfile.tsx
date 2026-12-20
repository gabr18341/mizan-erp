"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { TextInput } from "@/components/ui/inputs";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { Actions, Columns, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { updateCompanyProfileAction } from "../actions";
import { PROFILE_FIELDS, PROFILE_MAX, profilePayload, profileProblem, serverProfileErrors, storedProfile } from "../company-profile";
import type { ProfileField, ProfileForm } from "../company-profile";

/**
 * «بيانات الشركة» (Mizan missing fields M3): the company's legal identity printed at the top of its invoices, receipts and share pages. Saved
 * through company_profile_update with the fields that changed only (a field not sent stays). Only settings.manage opens the page (the RPC
 * checks it again). When taxes are on and no tax number is stored, the page says so first («أكمل بيانات شركتك»).
 */
export function CompanyProfile({ companyId, stored, taxEnabled }: {
  companyId: string; stored: Partial<Record<ProfileField, string | null>>; taxEnabled: boolean;
}) {
  const t = useTranslations("settings.companyProfile");
  const ui = useUiMessages();
  const router = useRouter();
  const form = useActionForm(updateCompanyProfileAction);
  const [saved, setSaved] = useState<ProfileForm>(() => storedProfile(stored));
  const [f, setF] = useState<ProfileForm>(saved);
  const [done, setDone] = useState(false);
  const payload = profilePayload(f, saved);
  const changed = Object.keys(payload).length > 0;
  const problems = Object.fromEntries(PROFILE_FIELDS.map((k) => [k, profileProblem(k, f[k])])) as Record<ProfileField, ReturnType<typeof profileProblem>>;
  const blocked = Object.values(problems).some(Boolean);
  const server = form.result && !form.result.ok ? serverProfileErrors(form.result.detail) : {};
  const taxMissing = taxEnabled && saved.tax_number.trim() === "";

  const errorOf = (k: ProfileField): string | undefined => {
    const p = problems[k];
    if (p) return p.code === "tooLong" ? t("errors.tooLong", { max: p.max }) : t(`errors.${p.code}`);
    if (server[k]) return k === "phone" || k === "email" ? t(`errors.${k}`) : t("errors.invalid");
    return undefined;
  };
  const edit = (k: ProfileField, v: string) => { setDone(false); setF((x) => ({ ...x, [k]: v })); };
  const field = (k: ProfileField, extra: { hint?: string; ltr?: boolean; type?: string; inputMode?: "tel" | "email"; autoComplete?: string } = {}) => (
    <TextInput label={t(fieldLabel(k))} value={f[k]} hint={extra.hint} error={errorOf(k)} maxLength={PROFILE_MAX[k] + 20}
      dir={extra.ltr ? "ltr" : undefined} type={extra.type} inputMode={extra.inputMode} autoComplete={extra.autoComplete ?? "off"}
      data-testid={`profile-${k}`} onChange={(e) => edit(k, e.target.value)} />
  );

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (blocked || !changed) return;
    setDone(false);
    const res = await form.submit({ companyId, profile: payload });
    if (res?.ok) {
      const p = (res.data as { profile?: Partial<Record<ProfileField, string | null>> } | null)?.profile;
      const next = storedProfile(p ?? { ...saved, ...payload });
      setSaved(next);
      setF(next);
      setDone(true);
      router.refresh();
    }
  }

  return (
    <Card>
      <Form onSubmit={submit}>
        <LeaveGuard when={changed && !form.pending} messages={ui.leave} />
        <Text>{t("intro")}</Text>
        {taxMissing ? <Alert tone="warning">{t("taxNeeded")}</Alert> : null}
        {done ? <Alert tone="success">{t("saved")}</Alert> : null}
        {form.error && Object.keys(server).length === 0 ? <Alert tone="error">{form.error}</Alert> : null}
        <Stack>
          {field("legal_name", { hint: t("legalNameHint") })}
          {field("name_en", { hint: t("nameEnHint"), ltr: true })}
          <Columns>
            {field("tax_number", { hint: t("taxNumberHint"), ltr: true })}
            {field("commercial_registration", { ltr: true })}
          </Columns>
          {field("address")}
          <Columns>
            {field("city")}
            {field("country")}
          </Columns>
          <Columns>
            {field("phone", { ltr: true, type: "tel", inputMode: "tel" })}
            {field("email", { ltr: true, type: "email", inputMode: "email", autoComplete: "email" })}
          </Columns>
          <Text variant="meta">{t("branchNote")}</Text>
        </Stack>
        <Actions>
          <Button variant="primary" type="submit" pending={form.pending} disabled={blocked || !changed} data-testid="profile-save">{t("save")}</Button>
        </Actions>
      </Form>
    </Card>
  );
}

/** The i18n key of a field's label (settings.companyProfile.<key>). */
function fieldLabel(k: ProfileField): "legalName" | "nameEn" | "taxNumber" | "commercialRegistration" | "address" | "city" | "country" | "phone" | "email" {
  const map = {
    legal_name: "legalName", name_en: "nameEn", tax_number: "taxNumber", commercial_registration: "commercialRegistration",
    address: "address", city: "city", country: "country", phone: "phone", email: "email",
  } as const;
  return map[k];
}
