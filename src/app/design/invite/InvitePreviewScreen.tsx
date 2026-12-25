"use client";

import { useTranslations } from "next-intl";
import { Button } from "@/components/ui/Button";
import { Field } from "@/components/ui/Field";
import { Stack } from "@/components/ui/layout";
import type { InviteStep, OpenInvite } from "@/features/platform/components/invite/invite-steps";
import { InviteEnd, InviteFailed, InviteOpen } from "@/features/platform/components/invite/InviteScreens";
import { OwnInvitations } from "@/features/platform/components/invite/OwnInvitations";
import type { OwnInvitation } from "@/types/platform";

// a realistic e-mail and a long company name: what the page must hold on a phone
const COMPANY = "شركة النيل الأزرق للتجارة العامة والاستيراد المحدودة";
const EMAIL = "sara.ahmed.accounts@nile-trading.example";
const invite: OpenInvite = { state: "open", companyName: COMPANY, role: "cashier", invitedEmail: EMAIL, inviterName: "أحمد الطيب", expiresAt: "2026-12-31T09:00:00Z", viewer: "none", companyId: "c1" };

const own: OwnInvitation = { memberId: "m1", companyName: COMPANY, role: "cashier", invitedEmail: invite.invitedEmail, inviterName: "أحمد الطيب", inviterEmail: "ahmed.eltayeb@nile-trading.example", expiresAt: invite.expiresAt, proved: true };
const DEAD = ["expired", "cancelled", "replaced", "accepted"] as const;

/** What the page draws in each state; nothing here is called. */
export function InvitePreviewScreen({ screen }: { screen: string }) {
  const t = useTranslations("invite");
  const n = useTranslations("errors");
  const two = useTranslations("twoStep");
  const dead = DEAD.find((d) => d === screen);
  if (dead) return <InviteEnd preview={{ state: dead, companyName: COMPANY }} />;
  if (screen === "unknown" || screen === "missing") return <InviteEnd preview={{ state: "unknown" }} missing={screen === "missing"} />;
  if (screen === "failed") return <InviteFailed error={n("network")} />;
  const mine = (invitations: OwnInvitation[], hasPassword = true) => <OwnInvitations own={{ invitations, hasPassword, passwordFresh: false, passwordDropped: !hasPassword, name: null }} otherwise={<InviteFailed error={n("network")} />} />;
  const at = (step: InviteStep, more: Partial<Parameters<typeof InviteOpen>[0]> = {}) => <InviteOpen invite={invite} step={step} {...more} />;
  switch (screen) {
    case "offer": return mine([own]);
    case "offer-code": return mine([{ ...own, proved: false }]);
    case "offer-none": return <OwnInvitations own={{ invitations: [], hasPassword: true, passwordFresh: false, passwordDropped: false, name: null }} />;
    case "code-resent": return at("code", { wait: 58, mail: "resent" });
    case "offer-many": return mine([own, { ...own, memberId: "m2", companyName: "صيدلية الشفاء", role: "accountant", inviterName: null, inviterEmail: null }]);
    case "code": return at("code", { wait: 47 });
    case "code-before": return at("code", { wait: 47, mail: "before" });
    case "code-wrong": return at("code", { fields: { code: "x" } });
    case "two-step": return at("twoStep", { twoStep: <Stack><Field label={two("code")} name="code" dir="ltr" /><Button variant="primary" block>{two("verify")}</Button></Stack> });
    case "account": return at("password", { invite: { ...invite, viewer: "invited", proved: true, hasPassword: true, name: "سارة أحمد" } });
    case "account-same": return at("password", { invite: { ...invite, viewer: "invited", proved: true, hasPassword: true, name: "سارة أحمد" }, fields: { password: n("fieldAt.password.same") } });
    case "ready": return at("ready", { error: t("join.othersOpen") });
    case "hour-over": return at("send", { notice: t("join.codeOld") });
    case "others-hour": return at("send", { notice: t("join.othersHourOver") });
    case "replaced-mine": return <InviteEnd preview={{ state: "replaced", companyName: COMPANY }} signedIn />;
    case "details-no-name": return at("details", { fields: { name: "x" } });
    case "account-no-name": return at("password", { invite: { ...invite, viewer: "invited", proved: true, hasPassword: true, name: null } });
    case "account-short": return at("password", { invite: { ...invite, viewer: "invited", proved: true, hasPassword: true, name: "سارة أحمد" }, fields: { password: n("fieldAt.password.too_small") } });
    case "details-dropped": return at("details", { invite: { ...invite, passwordDropped: true } });
    case "limit": return at("send", { error: n("rateLimited.emails") });
    case "details": return at("details");
    case "details-short": return at("details", { fields: { password: n("fieldAt.password.too_small") } });
    case "details-weak": return at("details", { fields: { password: n("fieldAt.password.weak") } });
    case "other": return at("other", { account: "ahmed.eltayeb@nile-trading.example" });
    case "member": return at("member");
    default: return at("send");
  }
}
