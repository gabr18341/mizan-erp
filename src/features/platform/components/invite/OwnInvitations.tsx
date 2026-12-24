"use client";

import { useTranslations } from "next-intl";
import { Fragment, useCallback, useEffect, useRef, useState } from "react";
import type { FormEvent, ReactNode } from "react";
import { AuthLoader } from "@/components/Loaders";
import { TurnstileWidget, useTurnstile } from "@/components/Turnstile";
import { Arrival } from "@/components/ui/Arrival";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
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
import type { OwnInvitation, OwnInvitations as Own } from "@/types/platform";
import { acceptInvitationAction, myInvitationsAction } from "../../actions";
import { inviteSignupSchema } from "../../schemas";
import { Challenge } from "../TwoStep";
import { joinedHref } from "./invite-steps";
import { Code, InviteFailed, InviteSheet, useRefusalFocus } from "./InviteScreens";
import { NameAndPassword } from "./NameAndPassword";

/**
 * The open invitations of the signed-in person's own confirmed e-mail (T010, my_invitations): offered before anybody of no company is asked to make one, and on /invite
 * when the address holds no invitation. Anybody may invite any address, so each is shown as what it is, with its sender's own address, and making his own company
 * (`otherwise`) stands beside it as an equal choice.
 *
 * Joining from here needs no link but a fresh proof of the mailbox (`proved`: a code or a link of an e-mail opened this session after the invitation was sent). Who came in
 * by his password is sent a code first. An account without a password chooses one here, whichever way he takes.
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
  const [resending, setResending] = useState(false);
  const joining = useRef<OwnInvitation | null>(null);
  const captcha = useTurnstile();
  const cooldown = useResendCooldown(coding?.to.invitedEmail ?? "");

  const signedOut = useRef(false);
  const read = useCallback(async (): Promise<Own | null> => {
    const res = await myInvitationsAction().catch(() => undefined);
    signedOut.current = res?.ok === false && res.code === "NOT_AUTHENTICATED";
    if (res?.ok) {
      setNobody(false); setFailed(null); setFactorId(null); setOwn(res.data);
      setShown((was) => [...was, ...res.data.invitations.filter((i) => !was.some((w) => w.memberId === i.memberId))]);
      return res.data;
    }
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

  /** Joins, or finds out why not: it is over (its card says so), or the mailbox must be proved first. */
  async function join(to: OwnInvitation): Promise<void> {
    joining.current = to;
    const res = await acceptInvitationAction({ memberId: to.memberId }).catch(() => undefined);
    if (res?.ok) {
      dropCodeSent();
      return leaveByDocument(joinedHref(res.data as { company_id: string; branch_id?: string | null }), window.location);
    }
    const unproved = (res?.detail as { errors?: { field: string }[] } | undefined)?.errors?.some((e) => e.field === "mailbox");
    if (res?.code !== "NOT_FOUND" && !unproved) return stop(words(res));
    const now = await read();
    const still = now?.invitations.find((i) => i.memberId === to.memberId);
    if (still && !still.proved) return sendCode(still);
    setCoding(null);
    stop(still ? { error: j("refused") } : {});
  }

  async function verify(to: OwnInvitation, data: FormData): Promise<void> {
    setBusy("code");
    setSaid({});
    const res = await browserAuth.verifyInviteCode(to.invitedEmail, String(data.get("code") ?? "")).catch(() => undefined);
    if (!res?.ok) return stop(words(res));
    joining.current = to;
    await goOn();
  }

  /** The session is new (a code, or the second step after it): what is true now, then on to the invitation he was joining. */
  async function goOn(): Promise<void> {
    const now = await read();
    if (!now) return setBusy(null); // the second step is asked for, or the page says that it could not read
    const to = joining.current && now.invitations.find((i) => i.memberId === joining.current!.memberId);
    if (to?.proved && now.hasPassword) return join(to);
    setCoding(null);
    stop({});
  }

  async function submit(way: string, data: FormData) {
    setBusy(way);
    setSaid({});
    let now = own;
    if (own && !own.hasPassword) {
      const parsed = inviteSignupSchema.safeParse({ name: String(data.get("name") ?? ""), password: String(data.get("password") ?? "") });
      if (!parsed.success) return stop(words(validationFailed(parsed.error)));
      now = await read(); // a password chosen meanwhile, in another place, stays
      if (!now) return setBusy(null);
      if (!now.hasPassword) {
        const res = await browserAuth.settlePassword(parsed.data.password, parsed.data.name).catch(() => undefined);
        if (!res?.ok) return stop(words(res));
        now = { ...now, hasPassword: true, name: parsed.data.name };
        setOwn(now);
      }
    }
    if (way === "own") { setBusy(null); return setLeaving(true); }
    const to = now?.invitations.find((i) => i.memberId === way);
    if (!to) return stop({});
    return to.proved ? join(to) : sendCode(to);
  }

  const box = useRefusalFocus({ pending: busy !== null, error: said.error ? "x" : null, fields: said.fields });
  const Frame = otherwise ? Card : Fragment;
  if (nobody) return otherwise ?? none ?? null;
  if (leaving && otherwise) return otherwise;
  // nobody invited him, he has a password: nothing to say here
  if (otherwise && own && shown.length === 0 && own.hasPassword) return otherwise;
  if (failed && !own) return <Frame><InviteFailed error={failed} onRetry={() => { setFailed(null); void read(); }} /></Frame>;
  if (factorId) return <Frame><Challenge factorId={factorId} onDone={() => void goOn()} /></Frame>;
  if (!own) return <AuthLoader />;

  if (coding) {
    return (
      <Frame>
        <Stack ref={box} gap="lg" data-testid="own-code">
          <InviteSheet invite={coding.to} offer />
          {said.error ?? failed ? <Banner tone="error">{said.error ?? failed}</Banner> : null}
          <Code step="code" invite={{ state: "open", viewer: "invited", ...coding.to }} mail={coding.mail} fields={said.fields} pending={busy === "code"} wait={cooldown.remaining}
            resending={resending} blocked={captcha.blocked} captcha={<TurnstileWidget captcha={captcha} action="resend" />}
            onSubmit={(data) => void verify(coding.to, data)}
            onResend={() => { setResending(true); setSaid({}); void sendCode(coding.to, true).finally(() => setResending(false)); }} />
          <Button variant="ghost" block onClick={() => { setCoding(null); setSaid({}); }}>{t("later")}</Button>
        </Stack>
      </Frame>
    );
  }

  const open = own.invitations;
  const many = shown.length > 1;
  const sends = open.some((i) => !i.proved);
  const title = open.length > 1 ? "many" : open.length === 1 ? "one" : own.hasPassword ? "noneTitle" : "setPassword";
  // several choices of one weight: no single main button among them
  const weight = otherwise || open.length > 1 ? "secondary" : "primary";
  return (
    <Frame>
      <Stack ref={box} gap="lg" data-testid="own-invitations">
        <Stack>
          <Heading level="page">{t(title)}</Heading>
          {open.length > 0 ? <Text>{t(otherwise ? "lead" : "leadNoOwn")}</Text> : own.hasPassword && !otherwise ? <Text>{t("noneText")}</Text> : null}
        </Stack>
        <Form gap="lg" onSubmit={(e: FormEvent<HTMLFormElement>) => {
          e.preventDefault();
          const by = (e.nativeEvent as SubmitEvent).submitter;
          void submit((by instanceof HTMLButtonElement && by.value) || open[0]?.memberId || "own", new FormData(e.currentTarget));
        }}>
          {said.error ?? failed ? <Banner tone="error">{said.error ?? failed}</Banner> : null}
          {own.hasPassword ? null : <Stack><Text>{t("choosePassword")}</Text><NameAndPassword email={shown[0]?.invitedEmail ?? ""} name={own.name} fields={said.fields} /></Stack>}
          {shown.map((i) => {
            const now = open.find((o) => o.memberId === i.memberId);
            if (!now) return <Arrival key={i.memberId} testId="own-gone"><Banner tone="warn">{t.rich("gone", { company: () => <bdi>{i.companyName}</bdi> })}</Banner></Arrival>;
            return (
              <Stack key={i.memberId}>
                <InviteSheet invite={now} level={2} offer />
                {now.proved ? null : <Text variant="meta">{t("needCode")}</Text>}
                <Button variant={weight} type="submit" name="way" value={i.memberId} block pending={busy === i.memberId} pendingLabel={now.proved ? j("pending") : undefined} disabled={busy !== null || (!now.proved && captcha.blocked)}>
                  {/* one element: a button lays its children side by side */}
                  <span>{now.proved ? (many ? t.rich("joinOne", { company: () => <bdi>{i.companyName}</bdi> }) : j("submit")) : t("sendCode")}</span>
                </Button>
              </Stack>
            );
          })}
          {sends ? <TurnstileWidget captcha={captcha} action="resend" /> : null}
          {!otherwise ? <Button variant="ghost" block href="/">{t(open.length > 0 ? "later" : "home")}</Button>
            : open.length === 0 && !own.hasPassword ? <Button variant="primary" type="submit" name="way" value="own" block pending={busy === "own"}>{t("continue")}</Button>
              : (
                <Panel>
                  <Stack>
                    <Heading>{t("createTitle")}</Heading>
                    <Text>{t("createText")}</Text>
                    <Button variant={open.length > 0 ? "secondary" : "primary"} type="submit" name="way" value="own" block pending={busy === "own"} disabled={busy !== null}>{t("create")}</Button>
                  </Stack>
                </Panel>
              )}
        </Form>
      </Stack>
    </Frame>
  );
}
