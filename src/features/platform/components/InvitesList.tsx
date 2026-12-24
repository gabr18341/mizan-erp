"use client";

import { useLocale, useTranslations } from "next-intl";
import { useState } from "react";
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

const NONE: InviteProgress = { expiresAt: null, expired: false, emailStatus: "none", emailAt: null, openedAt: null, signupAt: null };

/** A time as the members page writes it: the day and the hour in Khartoum, the same on the server and in the browser. */
export function useMoment() {
  const locale = useLocale();
  const f = new Intl.DateTimeFormat(locale === "en" ? "en-GB" : "ar-SD-u-nu-latn", { day: "numeric", month: "long", year: "numeric", hour: "numeric", minute: "2-digit", timeZone: "Africa/Khartoum" });
  return (iso: string) => f.format(new Date(iso));
}

/** The invitations not accepted yet (T010): one clear state for each, with its time, and «resend» for every one of them. */
export function InvitesList({ invites, progress, branchesOf, pending, onResend, onCancel, onEdit }: {
  invites: MemberRow[]; progress: Record<string, InviteProgress>; branchesOf: (m: MemberRow) => string; pending: boolean;
  onResend: (m: MemberRow) => void; onCancel: (m: MemberRow) => void; onEdit: (m: MemberRow) => void;
}) {
  const t = useTranslations("settings.members");
  const r = useTranslations("roles");
  const c = useTranslations("common");
  const moment = useMoment();
  const locale = useLocale();
  const day = (iso: string) => new Intl.DateTimeFormat(locale === "en" ? "en-GB" : "ar-SD-u-nu-latn", { dateStyle: "long", timeZone: "Africa/Khartoum" }).format(new Date(iso));
  const [asking, setAsking] = useState<{ id: string; kind: "resend" | "cancel" } | null>(null);
  if (invites.length === 0) return null;
  return (
    <Card>
      <Stack>
        <Heading>{t("invitesTitle")}</Heading>
        <Text variant="meta">{t("invitesLead")}</Text>
        <ProgressList label={t("invitesTitle")} rows={invites.map((m) => {
          const { state, at } = inviteState(progress[m.id] ?? NONE);
          const ask = asking?.id === m.id ? asking.kind : null;
          const p = progress[m.id];
          const ends = state !== "expired" && p?.expiresAt ? ` ${t("act.expires", { date: day(p.expiresAt) })}` : "";
          const who = <SrOnly>{m.email}</SrOnly>;
          return {
            id: m.id, asking: ask !== null,
            name: <bdi dir="ltr">{m.email}</bdi>,
            about: `${r.has(m.role) ? r(m.role) : m.role}${c("listComma")}${branchesOf(m)}`,
            state: <StatusBadge tone={stateTone(state)}>{t(`progress.${state}`)}</StatusBadge>,
            note: `${at ? `${moment(at)}. ` : ""}${t(`progressHint.${state}`)}.${ends}`,
            actions: ask ? (
              <>
                <Text variant="meta" as="span">{t(ask === "resend" ? "act.reissueConfirm" : "act.cancelConfirm")}</Text>
                <Button variant={ask === "resend" ? "primary" : "danger"} disabled={pending} onClick={() => { setAsking(null); (ask === "resend" ? onResend : onCancel)(m); }}>{c("confirm")}</Button>
                <Button onClick={() => setAsking(null)}>{c("cancel")}</Button>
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

export type IssuedLink = { email: string; url: string; mailed: boolean };

/**
 * The link just issued, once: only its hash is kept, so it cannot be shown again. It says whether the e-mail left, for then sending the link is optional.
 */
export function InviteLinkCard({ link, companyName }: { link: IssuedLink; companyName: string }) {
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
    <Card tone="ice">
      <Stack data-testid="invite-link">
        <Heading>{t.rich("inviteReady", { email: () => <bdi dir="ltr">{link.email}</bdi> })}</Heading>
        <Banner tone={link.mailed ? "success" : "warn"}>{t(link.mailed ? "mailSent" : "mailFailed")}</Banner>
        <Field label={t("linkLabel")} readOnly dir="ltr" value={link.url} onFocus={(e) => e.currentTarget.select()} />
        <Row>
          <Button variant={link.mailed ? "secondary" : "primary"} icon="clipboard" onClick={() => void copy()}>{t("copyLink")}</Button>
          <Button onClick={() => window.open(`https://wa.me/?text=${encodeURIComponent(t("whatsappText", { company: companyName, link: link.url }))}`, "_blank", "noopener,noreferrer")}>{t("whatsapp")}</Button>
          <LiveStatus>{copied ? t(copied === "yes" ? "copied" : "copyFailed") : null}</LiveStatus>
        </Row>
      </Stack>
    </Card>
  );
}
