"use client";

import { useTranslations } from "next-intl";
import { Button } from "@/components/ui/Button";
import { Field } from "@/components/ui/Field";
import { Stack } from "@/components/ui/layout";
import type { InviteStep, OpenInvite } from "@/features/platform/components/invite/invite-steps";
import { InviteEnd, InviteFailed, InviteOpen } from "@/features/platform/components/invite/InviteScreens";

const COMPANY = "شركة النيل للتجارة";
const invite: OpenInvite = { state: "open", companyName: COMPANY, role: "cashier", invitedEmail: "sara@example.test", inviterName: "أحمد الطيب", expiresAt: "2026-12-31T09:00:00Z", hasAccount: false, viewer: "none", companyId: "c1" };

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
  const at = (step: InviteStep, more: Partial<Parameters<typeof InviteOpen>[0]> = {}) => <InviteOpen invite={invite} step={step} {...more} />;
  switch (screen) {
    case "code": return at("code", { wait: 47 });
    case "code-wrong": return at("code", { fields: { code: "x" } });
    case "code-again": return at("codeAndPassword");
    case "password": return at("password");
    case "password-wrong": return at("password", { error: t("password.wrong") });
    case "two-step": return at("twoStep", { twoStep: <Stack><Field label={two("code")} name="code" dir="ltr" /><Button variant="primary" block>{t("join.twoStep")}</Button></Stack> });
    case "join": return at("join", { account: invite.invitedEmail });
    case "joining": return at("join", { account: invite.invitedEmail, pending: true });
    case "join-password": return at("joinWithPassword", { account: invite.invitedEmail });
    case "other": return at("other", { account: "ahmed@example.test" });
    case "member": return at("member");
    default: return at("signup");
  }
}
