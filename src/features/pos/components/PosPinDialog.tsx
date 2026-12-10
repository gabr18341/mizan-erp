"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import type { FormEvent } from "react";
import { FormDialog } from "@/components/ui/dialogs";
import { TextInput } from "@/components/ui/inputs";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { setPosPinAction } from "../actions";
import { normalizeDigits } from "@/pos/client-service";

const PIN = /^[0-9]{4,6}$/;

/** The message key of a pos_pin_set refusal (pinSetup.errors.<key>); never the raw code. */
export function posPinErrorKey(r: { code: string; detail?: unknown }): string {
  if (r.code === "VALIDATION_FAILED") {
    const c = (r.detail as { errors?: { code?: unknown }[] } | undefined)?.errors?.[0]?.code;
    return c === "same_as_approval_pin" ? "same_as_approval_pin" : "invalid";
  }
  return ["RATE_LIMITED", "INSUFFICIENT_PERMISSION", "NOT_AUTHENTICATED"].includes(r.code) ? r.code : "other";
}

/**
 * The signed-in member sets their own offline POS PIN (pos_pin_set; 4-6 digits, typed twice). The PIN goes to the server only, which
 * keeps its bcrypt hash; it is never logged, never kept on the device in plain text, and the inputs are cleared after each try.
 */
export function PosPinDialog({ open, companyId, onClose, onSaved }: { open: boolean; companyId: string; onClose: () => void; onSaved: () => Promise<void> }) {
  const t = useTranslations("pos");
  const [pin, setPin] = useState("");
  const [again, setAgain] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [pending, setPending] = useState(false);

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const a = normalizeDigits(pin.trim());
    const b = normalizeDigits(again.trim());
    setPin("");
    setAgain("");
    if (!PIN.test(a)) return setError(t("pinSetup.errors.invalid"));
    if (a !== b) return setError(t("pinSetup.mismatch"));
    if (!navigator.onLine) return setError(t("pinSetup.offline"));
    setPending(true);
    setError(null);
    try {
      const r = await setPosPinAction({ companyId, pin: a });
      if (!r.ok) return setError(t(`pinSetup.errors.${posPinErrorKey(r)}`));
      await onSaved();
    } catch (err) {
      setError(isStaleActionError(err) ? t("update.ready") : t("pinSetup.offline"));
    } finally {
      setPending(false);
    }
  }

  const close = () => {
    setPin("");
    setAgain("");
    setError(null);
    onClose();
  };
  const secret = { type: "password", inputMode: "numeric", autoComplete: "off", dir: "ltr", maxLength: 6,
    "data-1p-ignore": "true", "data-lpignore": "true", "data-bwignore": "true", "data-form-type": "other" } as const;

  return (
    <FormDialog open={open} title={t("pinSetup.title")} onClose={close} onSubmit={submit} pending={pending} error={error}
      submitLabel={t("pinSetup.submit")} cancelLabel={t("cancel")}>
      <Text>{t("pinSetup.description")}</Text>
      <TextInput label={t("pinSetup.pin")} value={pin} onChange={(e) => setPin(e.target.value)} {...secret} />
      <TextInput label={t("pinSetup.confirm")} value={again} onChange={(e) => setAgain(e.target.value)} {...secret} />
    </FormDialog>
  );
}
