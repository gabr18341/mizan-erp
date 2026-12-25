"use client";

import { useLocale, useTranslations } from "next-intl";
import { useEffect, useRef } from "react";
import type { FormEvent, ReactNode } from "react";
import { Arrival } from "@/components/ui/Arrival";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Form } from "@/components/ui/Form";
import { CodeField, InvitationEmail, InvitationEnd, InvitationSheet } from "@/components/ui/Invitation";
import { Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { emailCode } from "@/lib/actions/email-code";
import { leaveByDocument } from "@/lib/actions/two-step";
import type { InvitePreview, OwnInvitation } from "@/types/platform";
import type { InviteStep, OpenInvite } from "./invite-steps";
import { NameAndPassword } from "./NameAndPassword";

// What the invitation page draws (T010), with no call of its own: InviteJoin.tsx decides and calls, /design/invite shows every screen with sample data.

/** The parts of a sentence that are addresses keep their own direction. */
const rich = { email: (c: ReactNode) => <InvitationEmail>{String(c)}</InvitationEmail> };

export type StepProps = {
  invite: OpenInvite;
  step: InviteStep;
  /** The signed-in account's e-mail. */
  account?: string | null;
  pending?: boolean;
  error?: string | null;
  notice?: string | null;
  fields?: Record<string, string | undefined>;
  /** What is true of the code's e-mail: sent; sent again just now; or none now, a message had gone to this address less than a minute before. */
  mail?: "sent" | "resent" | "before";
  /** Seconds before another code may be asked for. */
  wait?: number;
  /** The anti-robot check of the step that needs one, and whether it still blocks its button. */
  captcha?: ReactNode;
  blocked?: boolean;
  resending?: boolean;
  /** The authenticator's own form (TwoStep.tsx). */
  twoStep?: ReactNode;
  onSubmit?: (data: FormData) => void;
  onResend?: () => void;
  onSwitch?: () => void;
};

const submitted = (fn?: (d: FormData) => void) => (e: FormEvent<HTMLFormElement>) => {
  e.preventDefault();
  fn?.(new FormData(e.currentTarget));
};

/** `offer`: named as what it is, an invitation somebody sent, and not as a thing to do; the sender's own address stands beside the name he typed. */
export function InviteSheet({ invite, level, offer }: { invite: Pick<OwnInvitation, "companyName" | "role" | "invitedEmail" | "inviterName" | "expiresAt"> & { inviterEmail?: string | null }; level?: 1 | 2; offer?: boolean }) {
  const t = useTranslations("invite");
  const r = useTranslations("roles");
  const locale = useLocale();
  const until = new Intl.DateTimeFormat(locale === "en" ? "en-GB" : "ar-SD-u-nu-latn", { dateStyle: "long", timeZone: "Africa/Khartoum" }).format(new Date(invite.expiresAt));
  return (
    <InvitationSheet
      level={level}
      title={t.rich(offer ? "own.title" : "title", { company: () => <bdi>{invite.companyName}</bdi> })}
      by={invite.inviterName ? t.rich(offer && invite.inviterEmail && invite.inviterEmail !== invite.inviterName ? "own.by" : "by", { name: () => <bdi>{invite.inviterName}</bdi>, email: () => <InvitationEmail>{invite.inviterEmail ?? ""}</InvitationEmail> }) : undefined}
      facts={[
        { label: t("role"), value: r.has(invite.role) ? r(invite.role) : invite.role },
        { label: t("email"), value: <bdi dir="ltr">{invite.invitedEmail}</bdi>, locked: t("emailFixed") },
        { label: t("until"), value: until },
      ]}
    />
  );
}

/** After a refusal of a field the focus stands in it. (The button that was pressed was off while the answer was awaited, and the browser drops its focus to the page.) */
export function useRefusalFocus(p: Pick<StepProps, "pending" | "fields">) {
  const box = useRef<HTMLDivElement>(null);
  const refused = !p.pending && Object.values(p.fields ?? {}).some(Boolean);
  useEffect(() => {
    if (!refused) return;
    const el = box.current?.querySelector<HTMLInputElement>("[aria-invalid=true]");
    el?.focus();
    el?.select();
  }, [refused, p.fields]);
  return box;
}

/** What was refused, where it is read next: it takes the focus each time it is said. */
export function Refused({ error, pending }: { error?: ReactNode; pending?: boolean }) {
  return error && !pending ? <Arrival testId="refused"><Banner tone="error">{error}</Banner></Arrival> : null;
}

export function InviteOpen(p: StepProps) {
  const box = useRefusalFocus(p);
  return (
    <Stack gap="lg">
      <InviteSheet invite={p.invite} />
      <Stack ref={box} data-testid={`invite-${p.step}`}>
        <Refused error={p.error} pending={p.pending} />
        {p.notice ? <Banner tone="info">{p.notice}</Banner> : null}
        <Step {...p} />
      </Stack>
    </Stack>
  );
}

function Step(p: StepProps) {
  switch (p.step) {
    case "send": return <Send {...p} />;
    case "code": return <Code {...p} />;
    case "details": case "password": return <Details account={p.invite} fields={p.fields} pending={p.pending} onSubmit={p.onSubmit} />;
    case "ready": return <Ready pending={p.pending} onSubmit={p.onSubmit} />;
    case "twoStep": return <TwoStep {...p} />;
    case "other": return <Other {...p} />;
    case "member": return <Member {...p} />;
  }
}

function Send(p: StepProps) {
  const t = useTranslations("invite.send");
  return (
    <Form onSubmit={submitted(p.onSubmit)}>
      <Text>{t.rich("lead", { ...rich, address: p.invite.invitedEmail })}</Text>
      {p.captcha}
      <Button variant="primary" type="submit" block pending={p.pending} pendingLabel={t("pending")} disabled={p.blocked}>{t("submit")}</Button>
    </Form>
  );
}

export function Code(p: StepProps) {
  const t = useTranslations("invite.code");
  const input = useRef<HTMLInputElement>(null);
  // he has just pressed «send me the code», or «resend» (whose button now counts down): the next thing he types is the code
  useEffect(() => { if (!p.resending) input.current?.focus(); }, [p.resending]);
  const wait = p.wait ?? 0;
  return (
    <Stack>
      <div role="status">
        <Text>{t.rich(p.mail === "before" ? (wait > 0 ? "before" : "beforeOver") : p.mail === "resent" ? "resent" : "sent", { ...rich, address: p.invite.invitedEmail })}</Text>
      </div>
      <Form onSubmit={submitted(p.onSubmit)}>
        <CodeField ref={input} read={emailCode} label={t("label")} name="code" required hint={t("hint")} error={p.fields?.code ? t("invalid") : undefined} />
        <Button variant="primary" type="submit" block pending={p.pending} pendingLabel={t("pending")}>{t("submit")}</Button>
      </Form>
      {wait > 0 ? null : p.captcha}
      <Button block onClick={p.onResend} pending={p.resending} disabled={wait > 0 || p.blocked}>{wait > 0 ? t("resendIn", { seconds: wait }) : t("resend")}</Button>
    </Stack>
  );
}

type Account = { invitedEmail: string; hasPassword?: boolean; passwordDropped?: boolean; name?: string | null };

/**
 * The last question before the company. An account without a password: his name and a password. One that has a password: a new one in its place, and a small line says why
 * and what it does to his other devices. The name is asked when the account has none.
 */
export function Details({ account, fields, pending, onSubmit, submit, pendingLabel }: {
  account: Account; fields?: StepProps["fields"]; pending?: boolean; onSubmit?: (data: FormData) => void; submit?: string; pendingLabel?: string;
}) {
  const t = useTranslations("invite.join");
  const box = useRef<HTMLDivElement>(null);
  useEffect(() => box.current?.querySelector<HTMLInputElement>("input:not([tabindex='-1'])")?.focus(), []);
  return (
    <Form onSubmit={submitted(onSubmit)}>
      <Stack ref={box}>
        <Text>{t(account.hasPassword ? "existing" : account.passwordDropped ? "dropped" : "newPassword")}</Text>
        <NameAndPassword email={account.invitedEmail} askName={!account.hasPassword || !account.name} existing={account.hasPassword} fields={fields} />
        {account.hasPassword ? <Text variant="meta">{t("existingWhy")}</Text> : null}
        <Button variant="primary" type="submit" block pending={pending} pendingLabel={pendingLabel ?? t("pending")}>{submit ?? t("submit")}</Button>
      </Stack>
    </Form>
  );
}

/** His password is set already: only the door is left. */
export function Ready({ pending, onSubmit }: Pick<StepProps, "pending" | "onSubmit">) {
  const t = useTranslations("invite.join");
  return (
    <Form onSubmit={submitted(onSubmit)}>
      <Text>{t("ready")}</Text>
      <Text variant="meta">{t("otherDevices")}</Text>
      <Button variant="primary" type="submit" block pending={pending} pendingLabel={t("pending")}>{t("submit")}</Button>
    </Form>
  );
}

export function TwoStep(p: Pick<StepProps, "twoStep">) {
  const t = useTranslations("twoStep");
  const i = useTranslations("invite.join");
  const box = useRef<HTMLDivElement>(null);
  // the code of the e-mail was just typed: the next thing he types is this one
  useEffect(() => box.current?.querySelector<HTMLInputElement>("input")?.focus(), []);
  return (
    <Stack ref={box}>
      <Text>{t("challengeLead")}</Text>
      {p.twoStep}
      <Text variant="meta">{t("lostDevice")}</Text>
      <Text variant="meta">{i("twoStepNotMine")}</Text>
    </Stack>
  );
}

function Other(p: StepProps) {
  const t = useTranslations("invite.other");
  return (
    <Stack>
      <Text testId="invite-other-text">{p.account ? t.rich("text", { ...rich, invited: p.invite.invitedEmail, address: p.account }) : t.rich("textNoEmail", { ...rich, invited: p.invite.invitedEmail })}</Text>
      <Button variant="primary" block icon="swap" onClick={p.onSwitch} pending={p.pending}>{t("submit")}</Button>
      <Text variant="meta">{t("note")}</Text>
    </Stack>
  );
}

function Member(p: StepProps) {
  const t = useTranslations("invite");
  return (
    <Stack>
      <Text>{t("member.text")}</Text>
      <Button variant="primary" block href={p.invite.companyId ? `/${p.invite.companyId}` : "/"}>{t("enter")}</Button>{/* branch-free: he comes from outside the company */}
    </Stack>
  );
}

const MARK = { expired: "clock", cancelled: "lock", replaced: "swap", accepted: "users", unknown: "receipt" } as const;

/** A link that no longer (or never) opened an invitation; `missing`: the page was opened with no invitation in its address. */
export function InviteEnd({ preview, missing, signedIn }: { preview: Exclude<InvitePreview, { state: "open" }>; missing?: boolean; /** an account is open here: the newer invitation may be shown to him without its link */ signedIn?: boolean }) {
  const t = useTranslations("invite");
  const key = missing ? "missing" : preview.state;
  const company = "companyName" in preview ? preview.companyName : null;
  return (
    <div data-testid={`invite-${key}`}>
      <InvitationEnd
        icon={MARK[preview.state]}
        title={t(`end.${key}.title`)}
        about={company ? t.rich("end.company", { company: () => <strong><bdi>{company}</bdi></strong> }) : undefined}
        next={t.has(`end.${key}.next`) ? t(`end.${key}.next`) : undefined}
        action={missing ? <Button block href="/login?next=/invite">{t("end.missing.signIn")}</Button> : preview.state === "accepted" ? <Button variant="primary" block href={preview.companyId ? `/${preview.companyId}` : "/"}>{t("enter")}</Button> : preview.state === "replaced" && signedIn ? <Button variant="primary" block onClick={() => leaveByDocument("/invite", window.location)}>{t("end.replaced.own")}</Button> : undefined} // branch-free: as above
      />
    </div>
  );
}

/** The link could not be read (no connection, too many tries). */
export function InviteFailed({ error, onRetry, pending }: { error: string; onRetry?: () => void; pending?: boolean }) {
  const t = useTranslations("invite");
  return (
    <Stack data-testid="invite-failed">
      <Banner tone="error">{error}</Banner>
      <Button variant="primary" block onClick={onRetry} pending={pending}>{t("retry")}</Button>
    </Stack>
  );
}
