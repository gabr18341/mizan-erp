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
import { dropCodeSent, readCodeSent, writeCodeSent } from "@/lib/auth/invite-code";
import { twoStepAuth } from "@/lib/auth/two-step-auth";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { useResendCooldown } from "@/lib/hooks/useResendCooldown";
import { forgetTillSession } from "@/lib/pos/till-session";
import type { InvitePreview } from "@/types/platform";
import { acceptInviteAction, logoutAction, previewInviteAction } from "../../actions";
import { inviteSignupSchema } from "../../schemas";
import { Challenge } from "../TwoStep";
import { inviteStep, joinedHref, ownCompany } from "./invite-steps";
import type { InviteStep, OpenInvite } from "./invite-steps";
import { InviteEnd, InviteFailed, InviteOpen } from "./InviteScreens";
import { OwnInvitations } from "./OwnInvitations";

/**
 * The invitation page (T010): from the link to inside the company, without leaving it, and one path for everybody: a code goes to the invited e-mail, he types it
 * here, and he is in. Between the two, a person whose account has no password yet gives his name and chooses one; a person with an account is asked for
 * nothing more (but his second step, when two-step is on), and his password is not touched. The link is read by member_invite_preview; every way ends in
 * member_accept_invite, which alone decides: it asks for a session of the invited, confirmed e-mail that a code opened after this link was issued.
 *
 * The token is read from the address (after «#») and sent in the body of a Server Action; it is kept nowhere. A password is typed only after the mailbox is proved, so
 * nothing is lost by a reload, and in another browser the same link begins again with a new code.
 */

const onHash = (cb: () => void) => {
  window.addEventListener("hashchange", cb);
  return () => window.removeEventListener("hashchange", cb);
};

type Read = { preview: InvitePreview; account: string | null };
type View = Read & { step: InviteStep | null };
type Said = { error?: string | null; notice?: string | null; fields?: Record<string, string | undefined> };

export function InviteJoin() {
  const hash = useSyncExternalStore(onHash, () => window.location.hash, () => null);
  // the page came to the browser and the address is not read yet
  if (hash === null) return <AuthLoader />;
  return <FromAddress key={hash} hash={hash} />;
}

/** No invitation in the address: those of his own e-mail when he is signed in (he came by the sign-in page), else the page says what it needs. */
function FromAddress({ hash }: { hash: string }) {
  const token = tokenFromHash(hash);
  if (token === null) return <OwnInvitations own={null} none={<InviteEnd preview={{ state: "unknown" }} missing />} />;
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
  const [resent, setResent] = useState(false);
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

  /** What the link says now, or the words of why it could not be read. Changes nothing, shows nothing. */
  const look = useCallback(async (): Promise<Read | string> => {
    try {
      const res = await previewInviteAction({ token });
      return res.ok ? res.data : message(res) ?? network;
    } catch (e) {
      return isStaleActionError(e) ? te("staleVersion") : network;
    }
  }, [token, network, message, te]);

  /** Shows the step that what was read calls for. */
  const show = useCallback((r: Read) => {
    const { preview } = r;
    if (preview.state !== "open") dropCodeSent(); // over: nothing to come back to
    setFailed(null);
    setView({ ...r, step: preview.state === "open" ? inviteStep(preview, { codeSent: readCodeSent(preview.invitedEmail) !== null }) : null });
  }, []);

  const read = useCallback(async (): Promise<InvitePreview | null> => {
    const r = await look();
    if (typeof r === "string") { setFailed(r); return null; }
    show(r);
    return r.preview;
  }, [look, show]);

  const started = useRef(false);
  useEffect(() => {
    if (started.current) return;
    started.current = true;
    void read();
  }, [read]);

  const step = view?.step ?? null;

  const go = (path: string) => {
    dropCodeSent();
    // a document, not the router: the session is new, and the router may hold pages of the one before
    leaveByDocument(path, window.location);
  };

  /** Something was refused: say it and keep the step. */
  function stop(next: Said) {
    setSaid(next);
    if (captcha.enabled) captcha.reset(); // a token is single use
    setBusy(false);
  }

  /** The one act: accept, then into the company. An account with two-step on is asked for its code first (`checked`: it was, a moment ago). */
  async function accept(checked = false): Promise<void> {
    if (!checked) {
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
    const now = await look();
    if (typeof now === "string") return stop(res ? words(res) : { error: now });
    const own = ownCompany(now.preview);
    if (own) return go(`/${own}`);
    show(now);
    stop(now.preview.state === "open" ? (res && !res.ok && res.code === "NOT_FOUND" ? { error: t("join.refused") } : words(res)) : {});
  }

  /** The mailbox is proved: in at once, or first a password for an account that has none. What the database says decides, not what this page remembers. */
  async function enter(): Promise<void> {
    const now = await look();
    if (typeof now === "string") return stop({ error: now });
    const p = now.preview;
    const own = ownCompany(p);
    if (own) return go(`/${own}`);
    if (p.state === "open" && p.viewer === "invited" && p.proved) dropCodeSent();
    show(now);
    if (p.state === "open" && p.viewer === "invited" && p.proved && p.hasPassword) return accept();
    stop({});
  }

  /** Asks for a code: «new» one was sent, «before»: the last message is less than a minute old and nothing was sent now, null: refused, and why was said. */
  async function sendCode(p: OpenInvite): Promise<"new" | "before" | null> {
    const res = await browserAuth.requestInviteCode({ email: p.invitedEmail, create: true }, captcha.token).catch(() => undefined);
    if (!res?.ok) { stop(words(res)); return null; }
    const { wait } = res.data;
    cooldown.start(wait ?? undefined);
    writeCodeSent(p.invitedEmail, wait !== null);
    if (captcha.enabled) captcha.reset();
    return wait === null ? "new" : "before";
  }

  async function send(p: OpenInvite) {
    // the page may have stood open for days: no code for a link that is over
    const now = await look();
    if (typeof now === "string") return stop({ error: now });
    const q = now.preview;
    if (q.state !== "open" || q.viewer === "other" || q.viewer === "member" || q.proved) { show(now); return stop({}); }
    setResent(false);
    if (!await sendCode(p)) return;
    show(now);
    setBusy(false);
  }

  async function verify(p: OpenInvite, data: FormData) {
    const res = await browserAuth.verifyInviteCode(p.invitedEmail, String(data.get("code") ?? "")).catch(() => undefined);
    if (res?.ok) return enter();
    // the answer was lost on the way (the code opened the session after all), or the invitation is over, or he finished in another place
    const now = !res || res.code !== "RATE_LIMITED" ? await look() : null;
    if (now && typeof now !== "string") {
      const q = now.preview;
      if (q.state !== "open") { show(now); return stop({}); }
      if (q.viewer === "invited" && q.proved) return enter();
    }
    return stop(words(res));
  }

  /** The first password of the account, and his name. Asked again right before: one chosen meanwhile, in another place, stays. */
  async function details(data: FormData) {
    const parsed = inviteSignupSchema.safeParse({ name: String(data.get("name") ?? ""), password: String(data.get("password") ?? "") });
    if (!parsed.success) return stop(words(validationFailed(parsed.error)));
    const now = await look();
    if (typeof now === "string") return stop({ error: now });
    const q = now.preview;
    if (q.state !== "open" || q.viewer !== "invited" || !q.proved) { show(now); return stop({}); }
    if (!q.hasPassword) {
      const res = await browserAuth.settlePassword(parsed.data.password, parsed.data.name).catch(() => undefined);
      if (!res?.ok) return stop(words(res));
    }
    return accept();
  }

  async function switchAccount() {
    setBusy(true);
    const res = await logoutAction().catch(() => undefined);
    if (!res?.ok) return stop({ error: ts("logoutFailed") });
    // as the shell's sign-out leaves this device
    dropSales(window.sessionStorage);
    forgetTillSession(window.localStorage);
    dropCodeSent();
    setSaid({});
    await read();
    setBusy(false);
  }

  async function resend(p: OpenInvite) {
    setResending(true);
    setSaid({});
    setResent(await sendCode(p) === "new");
    setResending(false);
  }

  if (failed && !view) return <InviteFailed error={failed} pending={busy} onRetry={() => { setBusy(true); void read().finally(() => setBusy(false)); }} />;
  if (!view) return <AuthLoader />;
  if (!invite || !step) return <InviteEnd preview={view.preview as Exclude<InvitePreview, { state: "open" }>} />;

  return (
    <InviteOpen
      key={step}
      invite={invite} step={step} account={view.account} pending={busy} error={said.error ?? failed} notice={said.notice} fields={said.fields}
      mail={readCodeSent(invite.invitedEmail)?.before ? "before" : resent ? "resent" : "sent"}
      wait={cooldown.remaining} resending={resending} blocked={captcha.blocked}
      captcha={step === "send" ? <TurnstileWidget captcha={captcha} action="login" /> : step === "code" ? <TurnstileWidget captcha={captcha} action="resend" /> : null}
      twoStep={factorId ? <Challenge factorId={factorId} label={t("join.twoStep")} onDone={() => { setBusy(true); void accept(true); }} /> : null}
      onSubmit={(data) => {
        setBusy(true);
        setSaid({});
        void (step === "send" ? send(invite) : step === "code" ? verify(invite, data) : step === "details" ? details(data) : accept());
      }}
      onResend={() => void resend(invite)}
      onSwitch={() => void switchAccount()}
    />
  );
}
