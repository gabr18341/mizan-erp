"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Field } from "@/components/ui/Field";
import { Form } from "@/components/ui/Form";
import { Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { TotpKey } from "@/components/ui/TotpKey";
import type { ActionResult } from "@/lib/actions/result";
import { leaveByDocument, leaveTwoStep } from "@/lib/actions/two-step";
import { twoStepAuth } from "@/lib/auth/two-step-auth";
import type { TwoStepEnrollment, TwoStepStatus } from "@/lib/auth/two-step-auth";
import { useActionMutation } from "@/lib/hooks/useActionMutation";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { forgetTillSession } from "@/lib/pos/till-session";
import { forgetNotes } from "@/lib/hooks/useNotify";
import { logoutAction } from "../actions";

/**
 * Two-step verification (T005 Task 13b). Every call goes through src/lib/auth/two-step-auth.ts (Supabase Auth MFA in the browser; the
 * session lands in the same cookies the server reads). The codes are read from the form when it is sent and the field is emptied: never
 * kept in React state, never logged. A wrong code is said in the field; anything else in one banner.
 */

/** The message of a failed step: the code field's own line, or the banner text. */
function useFailure() {
  const t = useTranslations("twoStep");
  const { message } = useErrorMessages();
  return (res: ActionResult<unknown> | undefined): { field?: string; banner?: string } => {
    if (!res) return { banner: message(undefined) ?? t("loadFailed") };
    if (res.ok) return {};
    const detail = res.detail as { errors?: { field: string }[]; reason?: string } | undefined;
    if (res.code === "VALIDATION_FAILED" && detail?.errors?.some((e) => e.field === "code")) return { field: t("codeInvalid") };
    if (detail?.reason === "mfa_disabled") return { banner: t("serverDisabled") };
    return { banner: message(res) ?? t("loadFailed") };
  };
}

/** One code field and its button. `onCode` gets the typed code; the form is emptied at once. */
function CodeForm({ label, onCode, pending, error, testId }: {
  label: string; onCode: (code: string) => void; pending: boolean; error?: string; testId: string;
}) {
  const t = useTranslations("twoStep");
  const box = useRef<HTMLDivElement>(null);
  // the field was off, or emptied, while the code was looked at: after a refusal he goes on typing where he was
  useEffect(() => { if (error && !pending) box.current?.querySelector("input")?.focus(); }, [error, pending]);
  function send(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const form = e.currentTarget;
    const code = String(new FormData(form).get("code") ?? "");
    form.reset();
    onCode(code);
  }
  return (
    <Stack ref={box} data-testid={testId}>
      <Form onSubmit={send}>
        <Field label={t("code")} name="code" inputMode="numeric" autoComplete="one-time-code" dir="ltr" maxLength={12} required error={error} />
        <Button variant="primary" type="submit" block pending={pending} pendingLabel={t("verifying")}>{label}</Button>
      </Form>
    </Stack>
  );
}

/** A new authenticator: «ابدأ الإعداد» asks GoTrue for one, then the QR and the key, then the first code confirms it. */
function Enroll({ onDone }: { onDone: () => void }) {
  const t = useTranslations("twoStep");
  const fail = useFailure();
  const [enrollment, setEnrollment] = useState<TwoStepEnrollment | null>(null);
  const [state, setState] = useState<{ pending: boolean; field?: string; banner?: string }>({ pending: false });

  async function start() {
    setState({ pending: true });
    const res = await twoStepAuth.twoStepEnroll().catch(() => undefined);
    if (res?.ok) { setEnrollment(res.data); setState({ pending: false }); } else setState({ pending: false, ...fail(res) });
  }
  async function verify(code: string) {
    if (!enrollment) return;
    setState({ pending: true });
    const res = await twoStepAuth.twoStepVerify(enrollment.factorId, code).catch(() => undefined);
    if (res?.ok) onDone(); else setState({ pending: false, ...fail(res) });
  }

  return (
    <Stack>
      {state.banner ? <Banner tone="error">{state.banner}</Banner> : null}
      {enrollment ? (
        <>
          <Text>{t("scan")}</Text>
          <TotpKey qr={enrollment.qr} secret={enrollment.secret} alt={t("qrAlt")} secretLabel={t("secretLabel")} />
          <CodeForm label={t("verify")} onCode={verify} pending={state.pending} error={state.field} testId="two-step-enroll" />
        </>
      ) : (
        <Button variant="primary" type="button" block onClick={start} pending={state.pending} pendingLabel={t("starting")}>{t("start")}</Button>
      )}
    </Stack>
  );
}

/** The challenge of a verified authenticator: the code makes this session aal2. `label`: the button, where the code also does what comes next (T010). */
export function Challenge({ factorId, onDone, label }: { factorId: string; onDone: () => void; label?: string }) {
  const t = useTranslations("twoStep");
  const fail = useFailure();
  const [state, setState] = useState<{ pending: boolean; field?: string; banner?: string }>({ pending: false });
  async function verify(code: string) {
    setState({ pending: true });
    const res = await twoStepAuth.twoStepVerify(factorId, code).catch(() => undefined);
    if (res?.ok) onDone(); else setState({ pending: false, ...fail(res) });
  }
  return (
    <Stack>
      {state.banner ? <Banner tone="error">{state.banner}</Banner> : null}
      <CodeForm label={label ?? t("verify")} onCode={verify} pending={state.pending} error={state.field} testId="two-step-challenge" />
    </Stack>
  );
}

function useStatus() {
  const [status, setStatus] = useState<TwoStepStatus | "failed" | null>(null);
  useEffect(() => {
    let live = true;
    twoStepAuth.twoStepStatus().then((r) => { if (live) setStatus(r.ok ? r.data : "failed"); }, () => { if (live) setStatus("failed"); });
    return () => { live = false; };
  }, []);
  return status;
}

/**
 * /two-step: the second step after the password. A verified authenticator => its code; none (a platform admin sent here by
 * MFA_REQUIRED, or a member who opened the page) => the setup. Then on to `next`. Sign-out is offered: there is no way around it here.
 */
export function TwoStepGate({ next, admin }: { next: string; admin: boolean }) {
  const t = useTranslations("twoStep");
  const status = useStatus();
  const logout = useActionMutation(logoutAction);
  // A full document load, not router.replace (final fix wave, CI on f8be6e9): when the proxy sent this aal1 session here from a client
  // navigation to `next`, the router cached `next` as a redirect to /two-step (Next 16 segment cache keeps the redirected route tree);
  // router.replace(next) then reused it, the aal2 page redirected back to `next`, and the user stayed on /two-step. A new document
  // carries the aal2 cookies and starts with an empty router cache.
  const done = () => leaveTwoStep(next, window.location);

  return (
    <Stack>
      {status === null ? <Text variant="meta">{t("starting")}</Text>
        : status === "failed" ? <Banner tone="error">{t("loadFailed")}</Banner>
        : status.factorId ? (
          <>
            <Text>{t("challengeLead")}</Text>
            <Challenge factorId={status.factorId} onDone={done} />
          </>
        ) : (
          <>
            {admin ? <Banner tone="info">{t("adminRequired")}</Banner> : null}
            <Text>{t("enrollLead")}</Text>
            <Enroll onDone={done} />
          </>
        )}
      <Text variant="meta">{t("lostDevice")}</Text>
      <Button type="button" block pending={logout.isPending} onClick={async () => {
        const res = await logout.mutateAsync(undefined).catch(() => null);
        // a document load, not the router: its cache may hold this session's «/ → /two-step» for the next account (final fix wave 2)
        if (res?.ok) { forgetNotes(); forgetTillSession(window.localStorage); leaveByDocument("/login", window.location); }
      }}>{t("signOut")}</Button>
    </Stack>
  );
}

/**
 * /reset-password: the recovery link signs in at aal1, and GoTrue changes the password of an account with a verified authenticator only at
 * aal2 (insufficient_aal otherwise). So such an account types its code here first; no authenticator, or already aal2, goes straight on.
 * A status that cannot be read also goes on: the password form then says MFA_REQUIRED if the code was needed after all.
 */
export function ResetTwoStep({ onReady }: { onReady: () => void }) {
  const t = useTranslations("twoStep");
  const status = useStatus();
  // the authenticator whose code is still missing in this session (null: nothing to ask)
  const factorId = status !== null && status !== "failed" && status.aal !== "aal2" ? status.factorId : null;
  useEffect(() => {
    if (status !== null && factorId === null) onReady();
  }, [status, factorId, onReady]);
  if (status === null) return <Text variant="meta">{t("starting")}</Text>;
  if (factorId === null) return null;
  return (
    <Stack>
      <Text>{t("resetLead")}</Text>
      <Challenge factorId={factorId} onDone={onReady} />
      <Text variant="meta">{t("lostDevice")}</Text>
    </Stack>
  );
}

/** «التحقق بخطوتين» in the member's own settings: the state, turning it on (setup), turning it off (a fresh code first). */
export function TwoStepSettings() {
  const t = useTranslations("twoStep");
  const router = useRouter();
  const fail = useFailure();
  const status = useStatus();
  const [mode, setMode] = useState<"idle" | "enroll" | "disable">("idle");
  const [factorId, setFactorId] = useState<string | null | undefined>(undefined);
  const [notice, setNotice] = useState<string | null>(null);
  const [state, setState] = useState<{ pending: boolean; field?: string; banner?: string }>({ pending: false });
  const current = factorId !== undefined ? factorId : status && status !== "failed" ? status.factorId : null;

  async function disable(code: string) {
    if (!current) return;
    setState({ pending: true });
    const res = await twoStepAuth.twoStepDisable(current, code).catch(() => undefined);
    if (res?.ok) { setFactorId(null); setMode("idle"); setNotice(t("disabled")); setState({ pending: false }); router.refresh(); }
    else setState({ pending: false, ...fail(res) });
  }
  async function enrolled() {
    const r = await twoStepAuth.twoStepStatus().catch(() => undefined);
    setFactorId(r?.ok ? r.data.factorId : null);
    setMode("idle");
    setNotice(t("enabled"));
    router.refresh();
  }

  if (status === null) return <Text variant="meta">{t("starting")}</Text>;
  if (status === "failed") return <Banner tone="error">{t("loadFailed")}</Banner>;
  return (
    <Stack>
      {notice ? <Banner tone="success">{notice}</Banner> : null}
      <Text>
        {t("statusLabel")}: <strong data-testid="two-step-status">{current ? t("on") : t("off")}</strong>
      </Text>
      {mode === "enroll" ? (
        <>
          <Text>{t("enrollLead")}</Text>
          <Enroll onDone={enrolled} />
          <Button type="button" onClick={() => setMode("idle")}>{t("cancel")}</Button>
        </>
      ) : mode === "disable" && current ? (
        <>
          {state.banner ? <Banner tone="error">{state.banner}</Banner> : null}
          <Text>{t("disableLead")}</Text>
          <CodeForm label={t("disable")} onCode={disable} pending={state.pending} error={state.field} testId="two-step-disable" />
          <Button type="button" onClick={() => setMode("idle")}>{t("cancel")}</Button>
        </>
      ) : current ? (
        <Button type="button" onClick={() => { setNotice(null); setMode("disable"); }}>{t("disable")}</Button>
      ) : (
        <Button variant="primary" type="button" onClick={() => { setNotice(null); setMode("enroll"); }}>{t("enable")}</Button>
      )}
      <Text variant="meta">{t("tillNote")}</Text>
    </Stack>
  );
}
