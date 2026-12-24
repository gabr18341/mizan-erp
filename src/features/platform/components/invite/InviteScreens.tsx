"use client";

import { useLocale, useTranslations } from "next-intl";
import { useEffect, useRef } from "react";
import type { FormEvent, ReactNode } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Form } from "@/components/ui/Form";
import { AccountForPassword, CodeField, InvitationEnd, InvitationSheet } from "@/components/ui/Invitation";
import { Actions, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { PasswordField } from "@/components/ui/PasswordField";
import { Text } from "@/components/ui/text";
import { emailCode } from "@/lib/actions/email-code";
import type { InvitePreview, OwnInvitation } from "@/types/platform";
import type { InviteStep, OpenInvite } from "./invite-steps";
import { NameAndPassword } from "./NameAndPassword";

// What the invitation page draws (T010), with no call of its own: InviteJoin.tsx decides and calls, /design/invite shows every screen with sample data.

const Email = ({ children }: { children: string }) => <bdi dir="ltr"><strong>{children}</strong></bdi>;
/** The parts of a sentence that are addresses keep their own direction. */
const rich = { email: (c: ReactNode) => <Email>{String(c)}</Email> };

export type StepProps = {
  invite: OpenInvite;
  step: InviteStep;
  /** The signed-in account's e-mail. */
  account?: string | null;
  pending?: boolean;
  error?: string | null;
  notice?: string | null;
  fields?: Record<string, string | undefined>;
  /** His name, when it is known (typed before a reload, or on his account): the field starts with it. */
  name?: string | null;
  /** No code was sent now: a message had gone to this address less than a minute before. */
  sentBefore?: boolean;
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
  onStartOver?: () => void;
  onSwitch?: () => void;
  onForgot?: () => void;
};

const submitted = (fn?: (d: FormData) => void) => (e: FormEvent<HTMLFormElement>) => {
  e.preventDefault();
  fn?.(new FormData(e.currentTarget));
};

export function InviteSheet({ invite, level }: { invite: Pick<OwnInvitation, "companyName" | "role" | "invitedEmail" | "inviterName" | "expiresAt">; level?: 1 | 2 }) {
  const t = useTranslations("invite");
  const r = useTranslations("roles");
  const locale = useLocale();
  const until = new Intl.DateTimeFormat(locale === "en" ? "en-GB" : "ar-SD-u-nu-latn", { dateStyle: "long", timeZone: "Africa/Khartoum" }).format(new Date(invite.expiresAt));
  return (
    <InvitationSheet
      level={level}
      title={t.rich("title", { company: () => <bdi>{invite.companyName}</bdi> })}
      by={invite.inviterName ? t.rich("by", { name: () => <bdi>{invite.inviterName}</bdi> }) : undefined}
      facts={[
        { label: t("role"), value: r.has(invite.role) ? r(invite.role) : invite.role },
        { label: t("email"), value: <bdi dir="ltr">{invite.invitedEmail}</bdi>, locked: t("emailFixed") },
        { label: t("until"), value: until },
      ]}
    />
  );
}

/**
 * After a refusal the focus stands where he goes on: the field that was refused, else the button that tries again. (A button that was pressed is disabled while
 * the answer is awaited, and the browser drops its focus to the page.)
 */
export function useRefusalFocus(p: Pick<StepProps, "pending" | "error" | "fields">) {
  const box = useRef<HTMLDivElement>(null);
  const refused = !p.pending && (!!p.error || Object.values(p.fields ?? {}).some(Boolean));
  useEffect(() => {
    if (!refused) return;
    const el = box.current?.querySelector<HTMLElement>("[aria-invalid=true]") ?? box.current?.querySelector<HTMLElement>("button[type=submit]:not([disabled]), button:not([disabled])");
    el?.focus();
    if (el instanceof HTMLInputElement) el.select();
  }, [refused, p.fields, p.error]);
  return box;
}

export function InviteOpen(p: StepProps) {
  const box = useRefusalFocus(p);
  return (
    <Stack gap="lg">
      <InviteSheet invite={p.invite} />
      <Stack ref={box} data-testid={`invite-${p.step}`}>
        {p.error ? <Banner tone="error">{p.error}</Banner> : null}
        {p.notice ? <Banner tone="info">{p.notice}</Banner> : null}
        <Step {...p} />
      </Stack>
    </Stack>
  );
}

function Step(p: StepProps) {
  switch (p.step) {
    case "signup": return <Signup {...p} />;
    case "code": case "codeAndPassword": return <Code {...p} />;
    case "password": return <Password {...p} />;
    case "join": case "joinWithPassword": return <Join {...p} />;
    case "twoStep": return <TwoStep {...p} />;
    case "other": return <Other {...p} />;
    case "member": return <Member {...p} />;
  }
}

function Signup(p: StepProps) {
  const t = useTranslations("invite.signup");
  return (
    <Form onSubmit={submitted(p.onSubmit)}>
      <NameAndPassword email={p.invite.invitedEmail} name={p.name} fields={p.fields} />
      {p.captcha}
      <Button variant="primary" type="submit" block pending={p.pending} pendingLabel={t("pending")} disabled={p.blocked}>{t("submit")}</Button>
    </Form>
  );
}

function Code(p: StepProps) {
  const t = useTranslations("invite.code");
  const input = useRef<HTMLInputElement>(null);
  // he has just pressed «create my account»: the next thing he types is the code
  useEffect(() => input.current?.focus(), []);
  const wait = p.wait ?? 0;
  return (
    <Stack>
      <div role="status">
        <Text>{t.rich(p.sentBefore ? (wait > 0 ? "before" : "beforeOver") : "sent", { ...rich, address: p.invite.invitedEmail })}</Text>
      </div>
      <Form onSubmit={submitted(p.onSubmit)}>
        <CodeField ref={input} read={emailCode} label={t("label")} name="code" required hint={t("hint")} error={p.fields?.code ? t("invalid") : undefined} />
        {p.step === "codeAndPassword" ? <><Text>{t("again")}</Text><NameAndPassword email={p.invite.invitedEmail} name={p.name} fields={p.fields} /></> : null}
        <Button variant="primary" type="submit" block pending={p.pending} pendingLabel={t("pending")}>{t("submit")}</Button>
      </Form>
      {wait > 0 ? null : p.captcha}
      <Button block onClick={p.onResend} pending={p.resending} disabled={wait > 0 || p.blocked}>{wait > 0 ? t("resendIn", { seconds: wait }) : t("resend")}</Button>
      {p.step === "codeAndPassword" ? <Button variant="ghost" block onClick={p.onStartOver}>{t("startOver")}</Button> : null}
    </Stack>
  );
}

function Password(p: StepProps) {
  const t = useTranslations("invite.password");
  const f = useTranslations("fields");
  const l = useTranslations("auth.login");
  return (
    <Form onSubmit={submitted(p.onSubmit)}>
      <Text>{t("lead")}</Text>
      <AccountForPassword email={p.invite.invitedEmail} />
      <PasswordField label={f("password")} showLabel={f("showPassword")} name="password" autoComplete="current-password" dir="ltr" required error={p.fields?.password} />
      <Actions><Link href="/forgot-password" tap onClick={p.onForgot}>{l("forgot")}</Link></Actions>
      {p.captcha}
      <Button variant="primary" type="submit" block pending={p.pending} pendingLabel={l("submitting")} disabled={p.blocked}>{t("submit")}</Button>
    </Form>
  );
}

function Join(p: StepProps) {
  const t = useTranslations("invite.join");
  return (
    <Form onSubmit={submitted(p.onSubmit)}>
      <Text>{t.rich("as", { ...rich, address: p.account ?? p.invite.invitedEmail })}</Text>
      {p.step === "joinWithPassword" ? <><Text>{t("choosePassword")}</Text><NameAndPassword email={p.invite.invitedEmail} name={p.name} fields={p.fields} /></> : null}
      <Button variant="primary" type="submit" block pending={p.pending} pendingLabel={t("pending")}>{t("submit")}</Button>
    </Form>
  );
}

function TwoStep(p: StepProps) {
  const t = useTranslations("twoStep");
  return (
    <Stack>
      <Text>{t("challengeLead")}</Text>
      {p.twoStep}
      <Text variant="meta">{t("lostDevice")}</Text>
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
export function InviteEnd({ preview, missing }: { preview: Exclude<InvitePreview, { state: "open" }>; missing?: boolean }) {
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
        action={preview.state === "accepted" ? <Button variant="primary" block href={preview.companyId ? `/${preview.companyId}` : "/"}>{t("enter")}</Button> : undefined} // branch-free: as above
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
