"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import type { FormEvent } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { TextInput } from "@/components/ui/inputs";
import { Row } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useNotify } from "@/lib/hooks/useNotify";
import { setPosPinAction } from "../actions";
import type { PosPinResult } from "../schemas";

const PIN = /^[0-9]{4,6}$/;
const ascii = (s: string) => s.trim().replace(/[٠-٩۰-۹]/g, (d) => String((d.charCodeAt(0) & 0xf) % 10));

/** The message of a pos_pin_set answer (settings.posPin.<key>, with its values): never the raw code, never which part was wrong. */
export function posPinMessage(r: ActionResult<PosPinResult>, nowMs: number): { key: string; values?: Record<string, number>; ok: boolean } {
  if (r.ok) {
    if (r.data.ok) return { key: r.data.has_pos_pin ? "saved" : "cleared", ok: true };
    if (r.data.locked_until) {
      const minutes = Math.max(1, Math.ceil((new Date(r.data.locked_until).getTime() - nowMs) / 60_000));
      return { key: "errors.locked", values: { minutes }, ok: false };
    }
    return { key: "errors.notAccepted", ok: false };
  }
  if (r.code === "VALIDATION_FAILED") {
    const c = (r.detail as { errors?: { code?: unknown }[] } | undefined)?.errors?.[0]?.code;
    return { key: c === "same_as_approval_pin" ? "errors.same_as_approval_pin" : "errors.invalid", ok: false };
  }
  return { key: ["RATE_LIMITED", "INSUFFICIENT_PERMISSION", "NOT_A_MEMBER", "NOT_AUTHENTICATED"].includes(r.code) ? `errors.${r.code}` : "errors.other", ok: false };
}

/**
 * The signed-in member's own offline POS PIN (pos_pin_set). A first PIN needs only the session; changing or clearing one needs the
 * current PIN. The PINs are read from the form when it is sent and the form is emptied at once: they are never kept in React state,
 * never logged, never stored by the app (the server keeps the bcrypt hash; the till receives it with its next refresh).
 */
export function PosPinSettings({ companyId, back = null }: { companyId: string; /** a validated `return` (nav round N2: «نقطة البيع» sent the member here) */ back?: string | null }) {
  const t = useTranslations("settings.posPin");
  const notify = useNotify();
  const [error, setError] = useErrorState<string | null>(null);
  const setMsg = ({ text, ok }: { text: string; ok: boolean }) => {
    setError(ok ? null : text);
    if (ok) notify.success(text, { key: "pos-pin", link: back ? { label: t("returnBack"), href: back } : undefined });
  };
  const [pending, setPending] = useState(false);

  async function send(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const form = e.currentTarget;
    const clear = (e.nativeEvent as SubmitEvent).submitter?.getAttribute("value") === "clear";
    const data = new FormData(form);
    const current = ascii(String(data.get("current") ?? ""));
    const pin = ascii(String(data.get("pin") ?? ""));
    const again = ascii(String(data.get("again") ?? ""));
    form.reset();
    if (current && !PIN.test(current)) return setMsg({ text: t("errors.invalid"), ok: false });
    if (clear && !current) return setMsg({ text: t("errors.currentRequired"), ok: false });
    if (!clear) {
      if (!PIN.test(pin)) return setMsg({ text: t("errors.invalid"), ok: false });
      if (pin !== again) return setMsg({ text: t("mismatch"), ok: false });
    }
    setPending(true);
    setError(null);
    try {
      const r = await setPosPinAction({ companyId, pin: clear ? null : pin, currentPin: current || null });
      const m = posPinMessage(r, Date.now());
      setMsg({ text: t(m.key, m.values), ok: m.ok });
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
        <ErrorAlert error={error} />
        <TextInput name="current" label={t("current")} hint={t("currentHint")} {...secret} />
        <TextInput name="pin" label={t("pin")} {...secret} />
        <TextInput name="again" label={t("confirm")} {...secret} />
        <Row>
          <Button type="submit" variant="primary" value="save" pending={pending}>{t("submit")}</Button>
          <Button type="submit" variant="danger" value="clear" disabled={pending}>{t("clear")}</Button>
          {back ? <Button variant="ghost" href={back}>{t("cancelBack")}</Button> : null}
        </Row>
      </Form>
    </Card>
  );
}
