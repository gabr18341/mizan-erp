"use client";

import { useTranslations } from "next-intl";
import { Fragment, useCallback, useEffect, useRef, useState } from "react";
import type { ReactNode } from "react";
import { AuthLoader } from "@/components/Loaders";
import { TurnstileWidget, useTurnstile } from "@/components/Turnstile";
import { Arrival } from "@/components/ui/Arrival";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Panel, Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { authReason } from "@/lib/actions/auth-errors";
import { validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { leaveByDocument } from "@/lib/actions/two-step";
import { browserAuth } from "@/lib/auth/browser-auth";
import { dropCodeSent } from "@/lib/auth/invite-code";
import { twoStepAuth } from "@/lib/auth/two-step-auth";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { useResendCooldown } from "@/lib/hooks/useResendCooldown";
import { closedHref, isClosed } from "@/lib/actions/closed-session";
import type { OwnInvitation, OwnInvitations as Own } from "@/types/platform";
import { acceptInvitationAction, myInvitationsAction } from "../../actions";
import { inviteSignupSchema } from "../../schemas";
import { Challenge } from "../TwoStep";
import { joinedHref, stillAsked } from "./invite-steps";
import { Code, Details, InviteFailed, InviteSheet, Ready, Refused, TwoStep, useRefusalFocus } from "./InviteScreens";
import { joinNow, rememberJoined } from "./join-now";

/**
 * The open invitations of the signed-in person's own confirmed e-mail (T010, my_invitations): offered before anybody of no company is asked to make one, and on /invite
 * when the address holds no invitation. Anybody may invite any address, so each is shown as what it is, with its sender's own address, and making his own company
 * (`otherwise`) stands beside it as an equal choice.
 *
 * He chooses; then what the choice still needs, one thing on a screen, under the invitation he chose: a code of his mailbox (`proved`: one opened this session after the
 * invitation was sent), the second step where the account has it, and a new password (or the first), after which the account is signed out
 * everywhere else. Making his own company needs only a first password, when he has none.
 */
type Said = { error?: ReactNode; fields?: Record<string, string | undefined> };

export function OwnInvitations({ own: given, otherwise, none }: { /** null: not read yet, or it could not be */ own: Own | null; otherwise?: ReactNode; /** what a signed-out visitor sees */ none?: ReactNode }) {
  const t = useTranslations("invite.own");
  const j = useTranslations("invite.join");
  const ta = useTranslations("auth");
  const { message, fieldErrors, network } = useErrorMessages();
  const [own, setOwn] = useState(given);
  /** Every invitation this page has shown, in their order: one that is over keeps its place and says so. */
  const [shown, setShown] = useState<OwnInvitation[]>(given?.invitations ?? []);
  const [failed, setFailed] = useState<string | null>(null);
  const [nobody, setNobody] = useState(false);
  const [factorId, setFactorId] = useState<string | null>(null);
  const [leaving, setLeaving] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);
  const [said, setSaid] = useState<Said>({});
  /** The invitation whose code is awaited, and what is true of its e-mail. */
  const [coding, setCoding] = useState<{ to: OwnInvitation; mail: "sent" | "resent" | "before" } | null>(null);
  /** What the password is asked for: an invitation he may join now, or his own company. */
  const [last, setLast] = useState<OwnInvitation | "own" | null>(null);
  const [resending, setResending] = useState(false);
  /** The one he chose, kept while a code and the second step are asked for. */
  const [joining, setJoining] = useState<OwnInvitation | null>(null);
  const captcha = useTurnstile();
  // one mailbox, so one wait, known before the code's own screen is there
  const cooldown = useResendCooldown(shown[0]?.invitedEmail ?? "");

  const signedOut = useRef(false);
  const read = useCallback(async (): Promise<Own | null> => {
    const res = await myInvitationsAction().catch(() => undefined);
    signedOut.current = res?.ok === false && res.code === "NOT_AUTHENTICATED";
    if (res?.ok) {
      setNobody(false); setFailed(null); setFactorId(null); setOwn(res.data);
      setShown((was) => [...was, ...res.data.invitations.filter((i) => !was.some((w) => w.memberId === i.memberId))]);
      return res.data;
    }
    if (res && isClosed(res)) { leaveByDocument(closedHref(window.location.pathname), window.location); return null; }
    if (res?.code === "NOT_AUTHENTICATED") { setNobody(true); return null; }
    if (res?.code === "MFA_REQUIRED") {
      const st = await twoStepAuth.twoStepStatus().catch(() => undefined);
      if (st?.ok && st.data.factorId) { setFactorId(st.data.factorId); return null; }
    }
    setFailed((res && message(res)) ?? network);
    return null;
  }, [message, network]);

  const started = useRef(given !== null);
  useEffect(() => {
    if (started.current) return;
    started.current = true;
    void read();
  }, [read]);

  // He went to sign in and comes back: the router kept this page as he left it, signed out. It is read again.
  useEffect(() => () => { if (signedOut.current) started.current = false; }, []);

  const stop = (next: Said) => {
    setSaid(next);
    setBusy(null);
    if (captcha.enabled) captcha.reset(); // a token is single use
  };
  const words = (res: ActionResult<unknown> | undefined): Said => {
    if (!res) return { error: network };
    if (authReason(res) === "captcha") return { error: ta("captchaFailed") };
    const fields = fieldErrors(res);
    return { error: Object.keys(fields).length ? null : message(res), fields };
  };

  async function sendCode(to: OwnInvitation, again = false): Promise<void> {
    const res = await browserAuth.requestInviteCode({ email: to.invitedEmail, create: false }, captcha.token).catch(() => undefined);
    if (!res?.ok) return stop(words(res));
    const { wait } = res.data;
    cooldown.start(wait ?? undefined);
    setCoding({ to, mail: wait !== null ? "before" : again ? "resent" : "sent" });
    stop({});
  }

  /** One of the choices. The list is read again first: no code, and no question, for an invitation that is over (its place says so). */
  async function choose(way: string): Promise<void> {
    setBusy(way);
    setSaid({});
    const now = await read();
    if (!now) return setBusy(null);
    if (way === "own") {
      if (now.hasPassword) setLeaving(true); else setLast("own");
      return stop({});
    }
    const to = now.invitations.find((i) => i.memberId === way);
    if (!to) return stop({});
    setJoining(to);
    if (!to.proved) return sendCode(to);
    setLast(to);
    stop({});
  }

  async function verify(to: OwnInvitation, data: FormData): Promise<void> {
    setBusy("code");
    setSaid({});
    const res = await browserAuth.verifyInviteCode(to.invitedEmail, String(data.get("code") ?? "")).catch(() => undefined);
    if (!res?.ok) return stop(words(res));
    setJoining(to);
    await goOn(to);
  }

  /** The session is new (a code, or the second step after it): what is true now, then on to the invitation he was joining. */
  async function goOn(chosen: OwnInvitation | null, why?: string): Promise<void> {
    const now = await read();
    if (!now) return setBusy(null); // the second step is asked for, or the page says that it could not read
    const to = now.invitations.find((i) => i.memberId === chosen?.memberId);
    setCoding(null);
    setLast(to?.proved ? to : null);
    stop(why && to ? { error: why } : {});
  }

  /** The password, every other session out (joinNow), and only then in: into the company that invited him, or on to his own. */
  async function finish(way: OwnInvitation | "own", data: FormData): Promise<void> {
    setBusy("last");
    setSaid({});
    if (own?.passwordFresh && way !== "own") return enter(way);
    const asked = data.has("name");
    const parsed = inviteSignupSchema.safeParse({ name: asked ? String(data.get("name")) : "-", password: String(data.get("password") ?? "") });
    if (!parsed.success) return stop(words(validationFailed(parsed.error)));
    const now = await read();
    if (!now) return setBusy(null);
    if (way !== "own" && !now.invitations.some((i) => i.memberId === way.memberId && i.proved)) return goOn(way, t("codeOld"));
    if (!now.passwordFresh) {
      const set = await browserAuth.choosePassword(parsed.data.password, asked ? parsed.data.name : "").catch(() => undefined);
      if (authReason(set) === "reauthenticate") { setLast(null); return stop({ error: t("codeOld") }); }
      if (!set?.ok) return stop(words(set));
    }
    // his own company has no door that asks: the other sessions are closed here all the same, as far as it goes
    if (way === "own") { await browserAuth.closeOthers().catch(() => undefined); setBusy(null); return setLeaving(true); }
    return enter(way);
  }

  /** The password is set: every other session out, and the door. */
  async function enter(way: OwnInvitation): Promise<void> {
    const res = await joinNow(() => acceptInvitationAction({ memberId: way.memberId }));
    if (res === "others") {
      const now = await read();
      if (now?.invitations.some((i) => i.memberId === way.memberId && !i.proved)) return goOn(way, j("othersHourOver"));
      return stop({ error: j("othersOpen") });
    }
    if (res?.ok) {
      dropCodeSent();
      rememberJoined();
      return leaveByDocument(joinedHref(res.data as { company_id: string; branch_id?: string | null }), window.location);
    }
    const asked = stillAsked(res);
    if (asked) return goOn(way, asked === "code" ? t("codeOld") : j("passwordAgain"));
    if (res?.code !== "NOT_FOUND") { await read(); return stop(words(res)); }
    await goOn(way); // over in this very moment: its place in the list says so
  }

  const box = useRefusalFocus({ pending: busy !== null, fields: said.fields });
  const Frame = otherwise ? Card : Fragment;
  if (nobody) return otherwise ?? none ?? null;
  if (leaving && otherwise) return otherwise;
  // nobody invited him, he has a password: nothing to say here
  if (otherwise && own && shown.length === 0 && own.hasPassword) return otherwise;
  if (failed && !own) return <Frame><InviteFailed error={failed} onRetry={() => { setFailed(null); void read(); }} /></Frame>;
  if (factorId) {
    return (
      <Frame>
        <Stack gap="lg">
          {joining ? <InviteSheet invite={joining} offer /> : null}
          <TwoStep twoStep={<Challenge factorId={factorId} onDone={() => void goOn(joining)} />} />
        </Stack>
      </Frame>
    );
  }
  if (!own) return <AuthLoader />;
  const refused = <Refused error={said.error ?? failed} pending={busy !== null} />;

  if (coding) {
    return (
      <Frame>
        <Stack ref={box} gap="lg" data-testid="own-code">
          <InviteSheet invite={coding.to} offer />
          {refused}
          <Code step="code" invite={{ state: "open", viewer: "invited", ...coding.to }} mail={coding.mail} fields={said.fields} pending={busy === "code"} wait={cooldown.remaining}
            resending={resending} blocked={captcha.blocked} captcha={<TurnstileWidget captcha={captcha} action="resend" />}
            onSubmit={(data) => void verify(coding.to, data)}
            onResend={() => { setResending(true); setSaid({}); void sendCode(coding.to, true).finally(() => setResending(false)); }} />
          <Button variant="ghost" block onClick={() => { setCoding(null); setSaid({}); }}>{t("later")}</Button>
        </Stack>
      </Frame>
    );
  }

  // an account without a password and without an invitation (any more): a first password is all that stands before his own company
  const asks = last ?? (otherwise && own.invitations.length === 0 && !own.hasPassword ? "own" : null);
  if (asks) {
    const account = { invitedEmail: shown[0]?.invitedEmail ?? "", hasPassword: own.hasPassword, passwordDropped: own.passwordDropped, name: own.name };
    return (
      <Frame>
        <Stack ref={box} gap="lg" data-testid="own-password">
          {asks === "own" ? <Heading level="page">{t("setPassword")}</Heading> : <InviteSheet invite={asks} offer />}
          {last === null ? shown.map((i) => <Gone key={i.memberId} company={i.companyName} />) : null}
          {refused}
          {asks !== "own" && own.passwordFresh ? <Ready pending={busy === "last"} onSubmit={(data) => void finish(asks, data)} /> : <Details account={account} fields={said.fields} pending={busy === "last"} submit={asks === "own" ? t("continue") : undefined} pendingLabel={asks === "own" ? t("continue") : undefined}
            onSubmit={(data) => void finish(asks, data)} />}
          {last ? <Button variant="ghost" block onClick={() => { setLast(null); setSaid({}); }}>{t("later")}</Button> : null}
        </Stack>
      </Frame>
    );
  }

  const open = own.invitations;
  const many = shown.length > 1;
  // several choices of one weight: no single main button among them
  const weight = otherwise || open.length > 1 ? "secondary" : "primary";
  return (
    <Frame>
      <Stack gap="lg" data-testid="own-invitations">
        <Stack>
          <Heading level="page">{t(open.length > 1 ? "many" : open.length === 1 ? "one" : "noneTitle")}</Heading>
          {open.length > 0 ? <Text>{t(otherwise ? "lead" : "leadNoOwn")}</Text> : otherwise ? null : <Text>{t("noneText")}</Text>}
        </Stack>
        {refused}
        {shown.map((i) => {
          const now = open.find((o) => o.memberId === i.memberId);
          if (!now) return <Gone key={i.memberId} company={i.companyName} />;
          return (
            <Stack key={i.memberId}>
              <InviteSheet invite={now} level={2} offer />
              {now.proved ? null : <Text variant="meta">{t("needCode")}</Text>}
              <Button variant={weight} block onClick={() => void choose(i.memberId)} pending={busy === i.memberId} disabled={busy !== null || (!now.proved && captcha.blocked)}>
                {/* one element: a button lays its children side by side */}
                <span>{now.proved ? (many ? t.rich("joinOne", { company: () => <bdi>{i.companyName}</bdi> }) : j("submit")) : t("sendCode")}</span>
              </Button>
            </Stack>
          );
        })}
        {open.some((i) => !i.proved) ? <TurnstileWidget captcha={captcha} action="resend" /> : null}
        {otherwise ? (
          <Panel>
            <Stack>
              <Heading>{t("createTitle")}</Heading>
              <Text>{t("createText")}</Text>
              <Button variant={open.length > 0 ? "secondary" : "primary"} block onClick={() => void choose("own")} pending={busy === "own"} disabled={busy !== null}>{t("create")}</Button>
            </Stack>
          </Panel>
        ) : <Button variant="ghost" block href="/">{t(open.length > 0 ? "later" : "home")}</Button>}
      </Stack>
    </Frame>
  );
}

/** An invitation that was over while the page stood open: named, in its own place. */
function Gone({ company }: { company: string }) {
  const t = useTranslations("invite.own");
  return <Arrival testId="own-gone"><Banner tone="warn">{t.rich("gone", { company: () => <bdi>{company}</bdi> })}</Banner></Arrival>;
}
