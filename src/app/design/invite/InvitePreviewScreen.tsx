"use client";

import { useTranslations } from "next-intl";
import { Button } from "@/components/ui/Button";
import { Field } from "@/components/ui/Field";
import { Stack } from "@/components/ui/layout";
import type { InviteStep, OpenInvite } from "@/features/platform/components/invite/invite-steps";
import { InviteEnd, InviteFailed, InviteOpen } from "@/features/platform/components/invite/InviteScreens";
import { OwnInvitations } from "@/features/platform/components/invite/OwnInvitations";
import type { OwnInvitation } from "@/types/platform";

const COMPANY = "شركة النيل للتجارة";
const invite: OpenInvite = { state: "open", companyName: COMPANY, role: "cashier", invitedEmail: "sara@example.test", inviterName: "أحمد الطيب", expiresAt: "2026-12-31T09:00:00Z", hasAccount: false, viewer: "none", companyId: "c1" };

const own: OwnInvitation = { memberId: "m1", companyName: COMPANY, role: "cashier", invitedEmail: invite.invitedEmail, inviterName: "أحمد الطيب", expiresAt: invite.expiresAt };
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
  const mine = (invitations: OwnInvitation[], hasPassword = true) => <OwnInvitations own={{ invitations, hasPassword, name: hasPassword ? null : "سارة أحمد" }} otherwise={<InviteFailed error={n("network")} />} />;
  const at = (step: InviteStep, more: Partial<Parameters<typeof InviteOpen>[0]> = {}) => <InviteOpen invite={invite} step={step} {...more} />;
  switch (screen) {
    case "offer": return mine([own]);
    case "offer-password": return mine([own], false);
    case "offer-many": return mine([own, { ...own, memberId: "m2", companyName: "صيدلية الشفاء", role: "accountant", inviterName: null }]);
    case "code": return at("code", { wait: 47 });
    case "code-before": return at("code", { wait: 47, sentBefore: true });
    case "code-wrong": return at("code", { fields: { code: "x" } });
    case "code-again": return at("codeAndPassword", { name: "سارة أحمد" });
    case "password": return at("password");
    case "password-wrong": return at("password", { fields: { password: t("password.wrong") } });
    case "two-step": return at("twoStep", { twoStep: <Stack><Field label={two("code")} name="code" dir="ltr" /><Button variant="primary" block>{t("join.twoStep")}</Button></Stack> });
    case "join": return at("join", { account: invite.invitedEmail });
    case "joining": return at("join", { account: invite.invitedEmail, pending: true });
    case "join-password": return at("joinWithPassword", { account: invite.invitedEmail, name: "سارة أحمد" });
    case "other": return at("other", { account: "ahmed@example.test" });
    case "member": return at("member");
    default: return at("signup");
  }
}
