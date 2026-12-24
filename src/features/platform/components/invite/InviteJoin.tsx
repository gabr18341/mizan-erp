"use client";

import { useTranslations } from "next-intl";
import { useCallback, useEffect, useRef, useState, useSyncExternalStore } from "react";
import { AuthLoader } from "@/components/Loaders";
import { TurnstileWidget, useTurnstile } from "@/components/Turnstile";
import { dropSales } from "@/features/sales/components/sale-stash-drop";
import { authReason } from "@/lib/actions/auth-errors";
import { tokenFromHash } from "@/lib/actions/invite-link";
import { validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { leaveByDocument } from "@/lib/actions/two-step";
import { browserAuth } from "@/lib/auth/browser-auth";
import { markResendSent } from "@/lib/auth/cooldown";
import { dropStash, readStash, writeStash } from "@/lib/auth/invite-stash";
import { twoStepAuth } from "@/lib/auth/two-step-auth";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { useResendCooldown } from "@/lib/hooks/useResendCooldown";
import { forgetTillSession } from "@/lib/pos/till-session";
import type { InvitePreview } from "@/types/platform";
import { acceptInviteAction, logoutAction, previewInviteAction } from "../../actions";
import { invitePasswordSchema, inviteSignupSchema } from "../../schemas";
import { Challenge } from "../TwoStep";
import { inviteStep, joinedHref, ownCompany } from "./invite-steps";
import type { InviteStep, OpenInvite } from "./invite-steps";
import { InviteEnd, InviteFailed, InviteOpen } from "./InviteScreens";

/**
 * The invitation page (T010): from the link to inside the company, without leaving it. The link is read (member_invite_preview), the step it calls for is
 * shown, and every way ends in the same act, member_accept_invite, which alone decides: it asks for a session whose confirmed e-mail is the
 * invited one. Nothing is accepted by opening the page: he presses a button.
 *
 * The token is read from the address (after «#») and sent in the body of a Server Action. The password lives in a ref between «create my account» and the
 * code, and is never stored: a reload asks for it again.
 */

const onHash = (cb: () => void) => {
  window.addEventListener("hashchange", cb);
  return () => window.removeEventListener("hashchange", cb);
};

type View = { preview: InvitePreview; account: string | null; step: InviteStep | null };
type Said = { error?: string | null; notice?: string | null; fields?: Record<string, string | undefined> };

export function InviteJoin() {
  const hash = useSyncExternalStore(onHash, () => window.location.hash, () => null);
  // the page came to the browser and the address is not read yet
  if (hash === null) return <AuthLoader />;
  return <FromAddress key={hash} hash={hash} />;
}

/** No invitation in the address: the one this browser was on (he comes back from his mailbox), else the page says what it needs. */
function FromAddress({ hash }: { hash: string }) {
  const [token] = useState(() => tokenFromHash(hash) ?? readStash()?.token ?? null);
  if (token === null) return <InviteEnd preview={{ state: "unknown" }} missing />;
  if (token === "") return <InviteEnd preview={{ state: "unknown" }} />;
  return <Invite token={token} />;
}

function Invite({ token }: { token: string }) {
  const t = useTranslations("invite");
  const ta = useTranslations("auth");
  const ts = useTranslations("shell");
  const te = useTranslations("errors");
  const { message, fieldErrors, network } = useErrorMessages();
  const [view, setView] = useState<View | null>(null);
  const [failed, setFailed] = useState<string | null>(null);
  const [said, setSaid] = useState<Said>({});
  const [busy, setBusy] = useState(false);
  const [resending, setResending] = useState(false);
  const [factorId, setFactorId] = useState<string | null>(null);
  const typed = useRef<{ name: string; password: string } | null>(null);
  const captcha = useTurnstile();
  const invite = view?.preview.state === "open" ? view.preview : null;
  const cooldown = useResendCooldown(invite?.invitedEmail ?? "");

  /** The words of a result that is not ok (undefined: the request itself failed). */
  const words = useCallback((res: ActionResult<unknown> | undefined): Said => {
    if (!res) return { error: network };
    if (authReason(res) === "captcha") return { error: ta("captchaFailed") };
    const fields = fieldErrors(res);
    return { error: Object.keys(fields).length ? null : message(res), fields };
  }, [network, ta, fieldErrors, message]);

  /** Reads the link and shows the step it calls for now. Changes nothing. */
  const read = useCallback(async (): Promise<InvitePreview | null> => {
    let res: Awaited<ReturnType<typeof previewInviteAction>> | undefined;
    try {
      res = await previewInviteAction({ token });
    } catch (e) {
      setFailed(isStaleActionError(e) ? te("staleVersion") : network);
      return null;
    }
    if (!res.ok) {
      setFailed(message(res) ?? network);
      return null;
    }
    const { preview, account } = res.data;
    setFailed(null);
    const stash = readStash();
    if (preview.state !== "open" && stash?.token === token) dropStash(); // over: nothing to come back to
    setView({ preview, account, step: preview.state === "open" ? inviteStep(preview, { stash, holds: typed.current !== null }) : null });
    return preview;
  }, [token, network, message, te]);

  const started = useRef(false);
  useEffect(() => {
    if (started.current) return;
    started.current = true;
    void read();
  }, [read]);

  // He opened the link of the confirmation e-mail beside the code, in another tab: this one moves on when he comes back to it.
  const step = view?.step ?? null;
  const waiting = step === "code" || step === "codeAndPassword";
  useEffect(() => {
    if (!waiting) return;
    const back = () => { if (document.visibilityState === "visible" && !document.hidden) void read(); };
    document.addEventListener("visibilitychange", back);
    return () => document.removeEventListener("visibilitychange", back);
  }, [waiting, read]);

  const go = (path: string) => {
    dropStash();
    typed.current = null;
    // a document, not the router: the session is new, and the router may hold pages of the one before
    leaveByDocument(path, window.location);
  };

  /** The one act: accept, then into the company. `fresh`: the account was made on this page, so it has no second step to ask for. */
  async function accept(fresh = false): Promise<void> {
    if (!fresh) {
      const st = await twoStepAuth.twoStepStatus().catch(() => undefined);
      if (st?.ok && st.data.factorId && st.data.aal !== "aal2") {
        setFactorId(st.data.factorId);
        setView((v) => v && { ...v, step: "twoStep" });
        setBusy(false);
        return;
      }
    }
    const res = await acceptInviteAction({ token }).catch(() => undefined);
    if (res?.ok) return go(joinedHref(res.data as { company_id: string; branch_id?: string | null }));
    // Refused or unheard: the link says what is true now. Joined after all (a second press, an answer that was lost) => in.
    const now = await read();
    const own = now ? ownCompany(now) : null;
    if (own) return go(`/${own}`);
    setSaid(now?.state === "open" ? (res && !res.ok && res.code === "NOT_FOUND" ? { error: t("join.refused") } : words(res)) : {});
    setBusy(false);
  }

  /** Something was refused: say it, keep the step (or read the step again when the refusal may have changed it). */
  function stop(next: Said, again = false) {
    setSaid(next);
    if (captcha.enabled) captcha.reset(); // a token is single use
    if (!again) return setBusy(false);
    void read().finally(() => setBusy(false));
  }

  async function signUp(p: OpenInvite, data: FormData) {
    const parsed = inviteSignupSchema.safeParse({ name: String(data.get("name") ?? ""), password: String(data.get("password") ?? "") });
    if (!parsed.success) return stop(words(validationFailed(parsed.error)));
    const res = await browserAuth.signUpInvited({ email: p.invitedEmail, ...parsed.data }, captcha.token).catch(() => undefined);
    // an account appeared since the page was opened: the page asks for its password
    if (res && !res.ok && res.code === "DUPLICATE") return stop({ notice: t("password.appeared") }, true);
    if (!res?.ok) return stop(words(res));
    if (res.data.signedIn) return accept(true); // a project without e-mail confirmation (local, CI)
    typed.current = parsed.data;
    writeStash({ token, email: p.invitedEmail, signup: true });
    if (!res.data.codeAlreadySent) markResendSent(p.invitedEmail); // the wait before «send again» runs from now
    if (captcha.enabled) captcha.reset();
    setSaid(res.data.codeAlreadySent ? { notice: t("code.already") } : {});
    setView((v) => v && { ...v, step: "code" });
    setBusy(false);
  }

  /** The account's password is the one he typed here, whoever began a sign-up with his address before (browser-auth.ts settlePassword). */
  async function settle(password: string, name?: string): Promise<void> {
    const res = await browserAuth.settlePassword(password, name).catch(() => undefined);
    if (!res?.ok) {
      typed.current = null; // the page then asks for the password beside «join»
      return stop(words(res), true);
    }
    const s = readStash();
    if (s) writeStash({ ...s, signup: false });
    return accept(true);
  }

  async function verify(p: OpenInvite, data: FormData) {
    let held = typed.current;
    if (!held) {
      const parsed = invitePasswordSchema.safeParse({ password: String(data.get("password") ?? "") });
      if (!parsed.success) return stop(words(validationFailed(parsed.error)));
      held = { name: "", password: parsed.data.password };
    }
    const res = await browserAuth.verifySignupCode(p.invitedEmail, String(data.get("code") ?? "")).catch(() => undefined);
    if (!res) return stop(words(res));
    if (!res.ok) {
      // wrong or old; or the account was confirmed in the meantime by the link of the same e-mail: then the next step is another one
      const now = await read();
      const confirmed = now?.state === "open" && (now.hasAccount || now.viewer === "invited");
      return stop(confirmed ? { notice: t("code.confirmed") } : words(res));
    }
    return settle(held.password, held.name || undefined);
  }

  async function signIn(p: OpenInvite, data: FormData) {
    const res = await browserAuth.signIn({ email: p.invitedEmail, password: String(data.get("password") ?? "") }, captcha.token).catch(() => undefined);
    if (res && !res.ok && res.code === "NOT_AUTHENTICATED") return stop({ error: t("password.wrong") });
    if (!res?.ok) return stop(words(res));
    return accept();
  }

  async function join(data: FormData) {
    if (typed.current) return settle(typed.current.password, typed.current.name || undefined);
    if (step !== "joinWithPassword") return accept();
    const parsed = invitePasswordSchema.safeParse({ password: String(data.get("password") ?? "") });
    return parsed.success ? settle(parsed.data.password) : stop(words(validationFailed(parsed.error)));
  }

  async function switchAccount() {
    setBusy(true);
    const res = await logoutAction().catch(() => undefined);
    if (!res?.ok) return stop({ error: ts("logoutFailed") });
    // as the shell's sign-out leaves this device
    dropSales(window.sessionStorage);
    forgetTillSession(window.localStorage);
    setSaid({});
    await read();
    setBusy(false);
  }

  async function resend(p: OpenInvite) {
    setResending(true);
    const res = await browserAuth.resendSignup(p.invitedEmail, { next: "/invite", captchaToken: captcha.token }).catch(() => undefined);
    if (captcha.enabled) captcha.reset();
    if (res?.ok) cooldown.start();
    setSaid(res?.ok ? { notice: t("code.resent") } : words(res));
    setResending(false);
  }

  if (failed && !view) return <InviteFailed error={failed} pending={busy} onRetry={() => { setBusy(true); void read().finally(() => setBusy(false)); }} />;
  if (!view) return <AuthLoader />;
  if (!invite || !step) return <InviteEnd preview={view.preview as Exclude<InvitePreview, { state: "open" }>} />;

  return (
    <InviteOpen
      key={step}
      invite={invite} step={step} account={view.account} pending={busy} error={said.error ?? failed} notice={said.notice} fields={said.fields}
      wait={cooldown.remaining} resending={resending} blocked={captcha.blocked}
      captcha={step === "signup" ? <TurnstileWidget captcha={captcha} action="signup" /> : step === "password" ? <TurnstileWidget captcha={captcha} action="login" />
        : waiting ? <TurnstileWidget captcha={captcha} action="resend" /> : null}
      twoStep={factorId ? <Challenge factorId={factorId} label={t("join.twoStep")} onDone={() => { setBusy(true); void accept(true); }} /> : null}
      onSubmit={(data) => {
        setBusy(true);
        setSaid({});
        void (step === "signup" ? signUp(invite, data) : waiting ? verify(invite, data) : step === "password" ? signIn(invite, data) : join(data));
      }}
      onResend={() => void resend(invite)}
      onStartOver={() => { dropStash(); setSaid({}); setView({ ...view, step: "signup" }); }}
      onSwitch={() => void switchAccount()}
      // back from the mail with a new password, he returns to this invitation and not to «create a company» (ResetPasswordForm)
      onForgot={() => writeStash({ token, email: invite.invitedEmail, signup: false })}
    />
  );
}
