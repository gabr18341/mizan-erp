"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { TextInput } from "@/components/ui/inputs";
import { Row } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useNotify } from "@/lib/hooks/useNotify";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { changePinAction, setPinAction } from "../actions";
import { APPROVAL_PIN, approvalPinMessage, asciiDigits, changePinMessage } from "./approval-pin-model";

/**
 * The signed-in member's OWN approval PIN (nav round N2, N4 item 7). my_pin_status decides the form: no PIN yet = set it (member_set_pin, first
 * set only); a PIN = change it, or remove it, with the current one (member_change_pin; a wrong current PIN counts toward the same lock as
 * approvals and says until when). The RPCs refuse the member's POS PIN. The PINs are read from the form when it is sent and the form is
 * emptied at once: never kept in React state, never logged. `back`: a validated `return`, offered once the PIN is saved.
 */
export function ApprovalPinSettings({ companyId, back, status }: {
  companyId: string; back: string | null;
  /** my_pin_status; null = not readable (the page then offers the first set, and the server says if a PIN already exists) */
  status: { hasApprovalPin: boolean; lockedUntil: string | null } | null;
}) {
  const t = useTranslations("settings.approvalPin");
  const c = useTranslations("common");
  const locale = useLocale();
  const router = useRouter();
  const notify = useNotify();
  const [error, setError] = useState<string | null>(null);
  const form = useRef<HTMLFormElement>(null);
  /** the question was answered «yes»: the next clear is sent */
  const sure = useRef(false);
  const setMsg = ({ text, ok }: { text: string; ok: boolean }) => {
    setError(ok ? null : text);
    if (ok) notify.success(text, { key: "approval-pin", link: back ? { label: t("returnBack"), href: back } : undefined });
  };
  const [pending, setPending] = useState(false);
  const [hasPin, setHasPin] = useState(!!status?.hasApprovalPin);
  // «احذف رمزي» asks once before it acts (review M13): the second press sends
  const [confirmClear, setConfirmClear] = useState(false);
  const when = (iso: string) => new Intl.DateTimeFormat(locale === "en" ? "en-GB" : "ar-SD-u-nu-latn", { dateStyle: "short", timeStyle: "short" }).format(new Date(iso));

  async function send(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const form = e.currentTarget;
    const clear = (e.nativeEvent as SubmitEvent).submitter?.getAttribute("value") === "clear";
    if (clear && !sure.current) { setConfirmClear(true); return; }
    sure.current = false;
    const data = new FormData(form);
    const current = asciiDigits(String(data.get("current") ?? ""));
    const pin = asciiDigits(String(data.get("pin") ?? ""));
    const again = asciiDigits(String(data.get("again") ?? ""));
    form.reset();
    if (hasPin && !APPROVAL_PIN.test(current)) return setMsg({ text: t("errors.currentInvalid"), ok: false });
    if (!clear && !APPROVAL_PIN.test(pin)) return setMsg({ text: t("errors.invalid"), ok: false });
    if (!clear && pin !== again) return setMsg({ text: t("mismatch"), ok: false });
    setPending(true);
    setError(null);
    try {
      if (hasPin) {
        const m = changePinMessage(await changePinAction({ companyId, currentPin: current, newPin: clear ? null : pin }));
        setMsg({ text: m.lockedUntil ? t(m.key, { until: when(m.lockedUntil) }) : t(m.key), ok: m.ok });
        if (m.ok && m.key === "cleared") { setHasPin(false); router.refresh(); }
      } else {
        const m = approvalPinMessage(await setPinAction({ companyId, pin }));
        setMsg({ text: t(m.key), ok: m.ok });
        // set now, or another tab set it meanwhile (pin/already_set): from here on it is a change
        if (m.ok || m.key === "errors.already_set") { setHasPin(true); router.refresh(); }
      }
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
      <Form onSubmit={send} formRef={form}>
        <Text>{t("description")}</Text>
        <Text variant="meta" testId="approval-pin-state">{hasPin ? t("stateSet") : t("stateNone")}</Text>
        {status?.lockedUntil && new Date(status.lockedUntil) > new Date() ? <Alert tone="warning">{t("errors.locked", { until: when(status.lockedUntil) })}</Alert> : null}
        <ErrorAlert error={error} />
        {hasPin ? <TextInput name="current" label={t("current")} {...secret} /> : null}
        <TextInput name="pin" label={t("pin")} hint={hasPin ? t("pinHintChange") : undefined} {...secret} />
        <TextInput name="again" label={t("confirm")} {...secret} />
        <Row>
          <Button type="submit" variant="primary" pending={pending}>{hasPin ? t("submitChange") : t("submit")}</Button>
          {hasPin ? <Button type="submit" variant="ghost" value="clear" disabled={pending}>{t("clear")}</Button> : null}
          {back ? <Button variant="ghost" href={back}>{t("cancelBack")}</Button> : null}
        </Row>
      </Form>
      <ConfirmDialog open={confirmClear} title={t("clear")} tone="danger" onClose={() => setConfirmClear(false)} confirmLabel={t("clearConfirm")} cancelLabel={c("cancel")}
        onConfirm={() => { sure.current = true; setConfirmClear(false); form.current?.requestSubmit(form.current.querySelector<HTMLButtonElement>("button[value=clear]")); }}>
        <Text>{t("clearWarning")}</Text>
      </ConfirmDialog>
    </Card>
  );
}
