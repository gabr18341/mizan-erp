"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { TextInput } from "@/components/ui/inputs";
import { Row } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { setPinAction } from "../actions";
import { APPROVAL_PIN, approvalPinMessage, asciiDigits } from "./approval-pin-model";

/**
 * The signed-in member's OWN approval PIN (member_set_pin; nav round N2), copied from the POS PIN page. The RPC asks for no current
 * PIN (a new one replaces the old) and refuses the member's POS PIN. The PINs are read from the form when it is sent and the form is
 * emptied at once: never kept in React state, never logged (the server keeps only the bcrypt hash). `back`: a validated `return`
 * (an approval dialog that sent the member here), offered once the PIN is saved.
 */
export function ApprovalPinSettings({ companyId, back }: { companyId: string; back: string | null }) {
  const t = useTranslations("settings.approvalPin");
  const [msg, setMsg] = useState<{ text: string; ok: boolean } | null>(null);
  const [pending, setPending] = useState(false);

  async function send(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const form = e.currentTarget;
    const data = new FormData(form);
    const pin = asciiDigits(String(data.get("pin") ?? ""));
    const again = asciiDigits(String(data.get("again") ?? ""));
    form.reset();
    if (!APPROVAL_PIN.test(pin)) return setMsg({ text: t("errors.invalid"), ok: false });
    if (pin !== again) return setMsg({ text: t("mismatch"), ok: false });
    setPending(true);
    setMsg(null);
    try {
      const m = approvalPinMessage(await setPinAction({ companyId, pin }));
      setMsg({ text: t(m.key), ok: m.ok });
    } catch (err) {
      setMsg({ text: isStaleActionError(err) ? t("errors.stale") : t("errors.network"), ok: false });
    } finally {
      setPending(false);
    }
  }

  const secret = { type: "password", inputMode: "numeric", autoComplete: "off", dir: "ltr", maxLength: 6,
    "data-1p-ignore": "true", "data-lpignore": "true", "data-bwignore": "true", "data-form-type": "other" } as const;

  return (
    <Card>
      <Form onSubmit={send}>
        <Text>{t("description")}</Text>
        {msg ? (
          <Alert tone={msg.ok ? "success" : "error"} action={msg.ok && back ? <Button variant="ghost" href={back}>{t("returnBack")}</Button> : undefined}>
            {msg.text}
          </Alert>
        ) : null}
        <TextInput name="pin" label={t("pin")} {...secret} />
        <TextInput name="again" label={t("confirm")} {...secret} />
        <Row>
          <Button type="submit" variant="primary" pending={pending}>{t("submit")}</Button>
          {back ? <Button variant="ghost" href={back}>{t("cancelBack")}</Button> : null}
        </Row>
      </Form>
    </Card>
  );
}
