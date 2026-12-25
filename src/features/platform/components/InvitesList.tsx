"use client";

import { useLocale, useTranslations } from "next-intl";
import { useState } from "react";
import type { ReactNode } from "react";
import { Arrival } from "@/components/ui/Arrival";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Field } from "@/components/ui/Field";
import { Row, Stack } from "@/components/ui/layout";
import { ProgressList } from "@/components/ui/ProgressList";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { LiveStatus } from "@/components/ui/states";
import { Heading, SrOnly, Text } from "@/components/ui/text";
import type { InviteProgress, MemberRow } from "@/types/platform";
import { inviteState, stateTone } from "./invite-progress";

const NONE: InviteProgress = { expiresAt: null, expired: false, emailStatus: "none", emailAt: null, openedAt: null, codeAt: null, provedAt: null, capped: false };

/** A time as the members page writes it: the day and the hour in Khartoum, the same on the server and in the browser. */
export function useMoment() {
  const locale = useLocale();
  const f = new Intl.DateTimeFormat(locale === "en" ? "en-GB" : "ar-SD-u-nu-latn", { day: "numeric", month: "long", year: "numeric", hour: "numeric", minute: "2-digit", timeZone: "Africa/Khartoum" });
  return (iso: string) => f.format(new Date(iso));
}

/** The invitations not accepted yet (T010): one clear state for each, with its time, and «resend» for every one of them. */
export function InvitesList({ invites, progress, branchesOf, pending, onResend, onCancel, onEdit, answer, gone, sendingId }: {
  invites: MemberRow[]; progress: Record<string, InviteProgress>; branchesOf: (m: MemberRow) => string; pending: boolean;
  onResend: (m: MemberRow) => void; onCancel: (m: MemberRow) => void; onEdit: (m: MemberRow) => void;
  /** What the last press answered: on the row it was pressed on, or (its row is gone) at the head of the list. */
  answer?: (memberId: string) => ReactNode;
  /** What the last press answered about an invitation that is no longer in the list. */
  gone?: ReactNode;
  /** The one whose new link is on its way. */
  sendingId?: string | null;
}) {
  const t = useTranslations("settings.members");
  const r = useTranslations("roles");
  const c = useTranslations("common");
  const moment = useMoment();
  const locale = useLocale();
  const day = (iso: string) => new Intl.DateTimeFormat(locale === "en" ? "en-GB" : "ar-SD-u-nu-latn", { dateStyle: "long", timeZone: "Africa/Khartoum" }).format(new Date(iso));
  const [asking, setAsking] = useState<{ id: string; kind: "resend" | "cancel" } | null>(null);
  if (invites.length === 0) return gone ?? null;
  return (
    <Card>
      <Stack>
        <Heading>{t("invitesTitle")}</Heading>
        <Text variant="meta">{t("invitesLead")}</Text>
        {gone}
        <ProgressList label={t("invitesTitle")} rows={invites.map((m) => {
          const { state, at } = inviteState(progress[m.id] ?? NONE);
          const ask = asking?.id === m.id ? asking.kind : null;
          const p = progress[m.id];
          const ends = state !== "expired" && p?.expiresAt ? ` ${t("act.expires", { date: day(p.expiresAt) })}` : "";
          const who = <SrOnly>{m.email}</SrOnly>;
          return {
            id: m.id, asking: ask !== null, 
            below: ask || (sendingId !== m.id && !answer?.(m.id)) ? undefined
              : <Stack>{sendingId === m.id ? <Arrival testId="sending"><LiveStatus>{t.rich("resending", { email: () => <bdi dir="ltr">{m.email}</bdi> })}</LiveStatus></Arrival> : null}{answer?.(m.id)}</Stack>,
            name: <bdi dir="ltr">{m.email}</bdi>,
            about: `${r.has(m.role) ? r(m.role) : m.role}${c("listComma")}${branchesOf(m)}`,
            state: sendingId === m.id ? <StatusBadge tone="neutral">{t("progress.sending")}</StatusBadge> : <StatusBadge tone={stateTone(state)}>{t(`progress.${state === "sentCapped" ? "sent" : state}`)}</StatusBadge>,
            note: `${at ? `${moment(at)}. ` : ""}${t(`progressHint.${state}`)}.${ends}`,
            actions: ask ? (
              <>
                <Arrival testId="asking"><Text variant="meta" as="span">{t(ask === "resend" ? "act.reissueConfirm" : "act.cancelConfirm")}</Text></Arrival>
                <Button variant={ask === "resend" ? "primary" : "danger"} disabled={pending} onClick={() => { setAsking(null); (ask === "resend" ? onResend : onCancel)(m); }}>{t(ask === "resend" ? "act.reissue" : "act.cancel")}</Button>
                <Button onClick={() => setAsking(null)}>{t(ask === "resend" ? "act.reissueNo" : "act.cancelNo")}</Button>
              </>
            ) : (
              <>
                <Button disabled={pending} onClick={() => setAsking({ id: m.id, kind: "resend" })}>{t("act.reissue")}{who}</Button>
                <Button variant="ghost" disabled={pending} onClick={() => onEdit(m)}>{t("edit.action")}{who}</Button>
                <Button variant="ghost" disabled={pending} onClick={() => setAsking({ id: m.id, kind: "cancel" })}>{t("act.cancel")}{who}</Button>
              </>
            ),
          };
        })} />
      </Stack>
    </Card>
  );
}

/** `capped`: this address had its invitation e-mails of the day, so none was sent for this link. */
export type IssuedLink = { email: string; url: string; mailed: boolean; capped?: boolean };

/**
 * The link just issued, once: only its hash is kept, so it cannot be shown again. It says whether the e-mail left, for then sending the link is optional.
 * It appears where he pressed and takes the focus, on a phone too (Arrival). `again`: the link of an invitation sent again, whose old link is dead.
 */
export function InviteLinkCard({ link, companyName, again = false, quiet = false }: { link: IssuedLink; companyName: string; again?: boolean; /** a later press was answered: the link stays, what was said of it goes */ quiet?: boolean }) {
  const t = useTranslations("settings.members");
  const [copied, setCopied] = useState<"yes" | "no" | null>(null);
  async function copy() {
    try {
      await navigator.clipboard.writeText(link.url);
      setCopied("yes");
    } catch {
      setCopied("no"); // a browser that refuses: the link stands beside it, selected on focus
    }
  }
  return (
    <Arrival>
    <Card tone="ice">
      <Stack data-testid="invite-link">
        <Heading>{t.rich("inviteReady", { email: () => <bdi dir="ltr">{link.email}</bdi> })}</Heading>
        {quiet ? null : <Banner tone={link.mailed ? "success" : "warn"}>{t(link.capped ? "mailCapped" : again ? (link.mailed ? "act.reissued" : "act.reissuedNoMail") : link.mailed ? "mailSent" : "mailFailed")}</Banner>}
        <Field label={t("linkLabel")} readOnly dir="ltr" value={link.url} onFocus={(e) => e.currentTarget.select()} />
        <Row>
          <Button variant={link.mailed ? "secondary" : "primary"} icon="clipboard" onClick={() => void copy()}>{t("copyLink")}</Button>
          <Button onClick={() => window.open(`https://wa.me/?text=${encodeURIComponent(t("whatsappText", { company: companyName, link: link.url }))}`, "_blank", "noopener,noreferrer")}>{t("whatsapp")}</Button>
          <LiveStatus>{copied ? t(copied === "yes" ? "copied" : "copyFailed") : null}</LiveStatus>
        </Row>
      </Stack>
    </Card>
    </Arrival>
  );
}
