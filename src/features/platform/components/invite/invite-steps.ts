// Pure rules of the invitation page (T010): which step a person sees, from what the link says (member_invite_preview) and what this page knows.
import type { InvitePreview } from "@/types/platform";

export type OpenInvite = Extract<InvitePreview, { state: "open" }>;

/**
 * signup: a name and a password, then a code is sent. code: the code (this page still holds the name and the password). codeAndPassword: the code, after the page was
 * reloaded, with the two again. password: he has an account and its password. join: signed in as the invited e-mail, one button. joinWithPassword: the
 * same, but the account has no password yet. twoStep: the authenticator's code. other: another account. member: in already.
 */
export type InviteStep = "signup" | "code" | "codeAndPassword" | "password" | "join" | "joinWithPassword" | "twoStep" | "other" | "member";

/** `codeSent`: this tab asked for a code for this e-mail within the hour. `holds`: the page still has the name and the password he typed (never stored). */
export function inviteStep(p: OpenInvite, ctx: { codeSent: boolean; holds: boolean }): InviteStep {
  if (p.viewer === "member" || p.viewer === "other") return p.viewer;
  if (p.viewer === "invited") return p.hasPassword === false && !ctx.holds ? "joinWithPassword" : "join";
  if (p.hasAccount) return "password";
  return ctx.codeSent ? (ctx.holds ? "code" : "codeAndPassword") : "signup";
}

/** The company a member is led to, whatever the link's state says beside it; null when he is not one (or not signed in). */
export function ownCompany(p: InvitePreview): string | null {
  return p.state === "accepted" || p.state === "open" ? p.companyId ?? null : null;
}

/** Where he lands: his company, at his one branch when he has one. */
export function joinedHref(d: { company_id: string; branch_id?: string | null }): string {
  return d.branch_id ? `/${d.company_id}?branch=${d.branch_id}` : `/${d.company_id}`;
}
