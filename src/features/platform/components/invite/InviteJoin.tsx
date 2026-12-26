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
import { forgetNotes } from "@/lib/hooks/useNotify";
import { acceptInviteAction, logoutAction, previewInviteAction } from "../../actions";
import { inviteSignupSchema } from "../../schemas";
import { Challenge } from "../TwoStep";
import { inviteStep, joinedHref, ownCompany, stillAsked } from "./invite-steps";
import type { InviteStep, OpenInvite } from "./invite-steps";
import { InviteEnd, InviteFailed, InviteOpen } from "./InviteScreens";
import { joinNow, rememberJoined } from "./join-now";
import { OwnInvitations } from "./OwnInvitations";

/**
 * The invitation page (T010): from the link to inside the company, without leaving it, and one path for everybody: a code goes to the invited e-mail, he types it
 * here, then a new password, and he is in. Before anybody joins the account is signed out everywhere else: who held this mailbox before him, and may know the old
 * password, does not come in behind him. The link is read by member_invite_preview; every way ends in
 * member_accept_invite, which alone decides: it asks for a session of the invited, confirmed e-mail that a code opened after this link was issued and within the hour, a password set after that, and no other session.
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

  /** As show; and where the mailbox is proved and the account has two-step on, the authenticator's code comes before the password (Supabase asks for it). */
  const arrive = useCallback(async (r: Read): Promise<void> => {
    if (r.preview.state === "open" && r.preview.viewer === "invited" && r.preview.proved) {
      dropCodeSent();
      const st = await twoStepAuth.twoStepStatus().catch(() => undefined);
      if (st?.ok && st.data.factorId && st.data.aal !== "aal2") {
        setFactorId(st.data.factorId);
        setFailed(null);
        return setView({ ...r, step: "twoStep" });
      }
    }
    show(r);
  }, [show]);

  const read = useCallback(async (): Promise<void> => {
    const r = await look();
    if (typeof r === "string") return setFailed(r);
    return arrive(r);
  }, [look, arrive]);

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

  /** The one act: every other session out, accept, then into the company. */
  async function accept(): Promise<void> {
    const res = await joinNow(() => acceptInviteAction({ token }));
    if (res !== "others" && res?.ok) {
      rememberJoined();
      return go(joinedHref(res.data as { company_id: string; branch_id?: string | null }));
    }
    // Refused or unheard: the link says what is true now. Joined after all (a second press, an answer that was lost) => in.
    const now = await look();
    if (typeof now === "string") return stop(res === "others" ? { error: t("join.othersOpen") } : res ? words(res) : { error: now });
    const own = ownCompany(now.preview);
    if (own) { rememberJoined(); return go(`/${own}`); }
    await arrive(now);
    // past the hour he is back at the code: «press join» would name a button that is not there
    if (now.preview.state === "open" && res === "others") return stop(now.preview.proved ? { error: t("join.othersOpen") } : { notice: t("join.othersHourOver") });
    if (res === "others") return stop({});
    const asked = stillAsked(res);
    if (now.preview.state === "open" && asked) return stop({ notice: asked === "code" ? t("join.codeOld") : t("join.passwordAgain") });
    stop(now.preview.state === "open" ? (res && !res.ok && res.code === "NOT_FOUND" ? { error: t("join.refused") } : words(res)) : {});
  }

  /** The mailbox is proved, or something else is true by now: what the database says decides, not what this page remembers. */
  async function enter(): Promise<void> {
    const now = await look();
    if (typeof now === "string") return stop({ error: now });
    const own = ownCompany(now.preview);
    if (own) return go(`/${own}`);
    await arrive(now);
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
    // for who invited him: he got as far as this. Nothing waits for it, and nothing is lost without it
    void previewInviteAction({ token, codeAsked: true }).catch(() => undefined);
    return wait === null ? "new" : "before";
  }

  async function send(p: OpenInvite) {
    // the page may have stood open for days: no code for a link that is over
    const now = await look();
    if (typeof now === "string") return stop({ error: now });
    const q = now.preview;
    if (q.state !== "open" || q.viewer === "other" || q.viewer === "member" || q.proved) { await arrive(now); return stop({}); }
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

  /** The password (his first, or a new one), every other session out, and only then in. */
  async function details(data: FormData) {
    const asked = data.has("name");
    // said before anything is sent
    const parsed = inviteSignupSchema.safeParse({ name: asked ? String(data.get("name")) : "-", password: String(data.get("password") ?? "") });
    if (!parsed.success) return stop(words(validationFailed(parsed.error)));
    const now = await look();
    if (typeof now === "string") return stop({ error: now });
    const q = now.preview;
    if (q.state !== "open" || q.viewer !== "invited" || !q.proved) { await arrive(now); return stop(q.state === "open" && q.viewer !== "member" ? { notice: t("join.codeOld") } : {}); }
    // set already: the answer to an earlier press was lost, and this one would be refused as the same
    if (q.passwordFresh) return accept();
    const res = await browserAuth.choosePassword(parsed.data.password, asked ? parsed.data.name : "").catch(() => undefined);
    if (authReason(res) === "reauthenticate") { setView({ ...now, step: "send" }); return stop({ notice: t("join.codeOld") }); }
    if (!res?.ok) return stop(words(res));
    return accept();
  }

  async function switchAccount() {
    setBusy(true);
    const res = await logoutAction().catch(() => undefined);
    if (!res?.ok) return stop({ error: ts("logoutFailed") });
    // as the shell's sign-out leaves this device
    forgetNotes();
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
  if (!invite || !step) return <InviteEnd preview={view.preview as Exclude<InvitePreview, { state: "open" }>} signedIn={view.account !== null} />;

  return (
    <InviteOpen
      key={step}
      invite={invite} step={step} account={view.account} pending={busy} error={said.error ?? failed} notice={said.notice} fields={said.fields}
      mail={readCodeSent(invite.invitedEmail)?.before ? "before" : resent ? "resent" : "sent"}
      wait={cooldown.remaining} resending={resending} blocked={captcha.blocked}
      captcha={step === "send" ? <TurnstileWidget captcha={captcha} action="login" /> : step === "code" ? <TurnstileWidget captcha={captcha} action="resend" /> : null}
      twoStep={factorId ? <Challenge factorId={factorId} onDone={() => { setBusy(true); void enter(); }} /> : null}
      onSubmit={(data) => {
        setBusy(true);
        setSaid({});
        void (step === "send" ? send(invite) : step === "code" ? verify(invite, data) : step === "ready" ? accept() : details(data));
      }}
      onResend={() => void resend(invite)}
      onSwitch={() => void switchAccount()}
    />
  );
}
