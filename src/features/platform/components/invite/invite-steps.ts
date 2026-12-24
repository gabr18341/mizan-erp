// Pure rules of the invitation page (T010): which step a person sees, from what the link says (member_invite_preview) and what this browser remembers.
import type { InviteStash } from "@/lib/auth/invite-stash";
import type { InvitePreview } from "@/types/platform";

export type OpenInvite = Extract<InvitePreview, { state: "open" }>;

/**
 * signup: a name and a password. code: the 6 digits (this page still holds the password). codeAndPassword: the digits, after the page was reloaded, with
 * the password again. password: he has an account. join: signed in as the invited e-mail, one button. joinWithPassword: the same, but the account was
 * confirmed by the link of the e-mail and its password is not settled. twoStep: the authenticator's code. other: another account. member: in already.
 */
export type InviteStep = "signup" | "code" | "codeAndPassword" | "password" | "join" | "joinWithPassword" | "twoStep" | "other" | "member";

const sameEmail = (a: string, b: string) => a.trim().toLowerCase() === b.trim().toLowerCase();

/** `holds`: this page still has the name and the password he typed a moment ago (never stored: a reload loses them). */
export function inviteStep(p: OpenInvite, ctx: { stash: Pick<InviteStash, "email" | "signup"> | null; holds: boolean }): InviteStep {
  if (p.viewer === "member" || p.viewer === "other") return p.viewer;
  const signingUp = ctx.stash !== null && ctx.stash.signup && sameEmail(ctx.stash.email, p.invitedEmail);
  if (p.viewer === "invited") return signingUp && !ctx.holds ? "joinWithPassword" : "join";
  if (p.hasAccount) return "password";
  return signingUp ? (ctx.holds ? "code" : "codeAndPassword") : "signup";
}

/** The company a member is led to, whatever the link's state says beside it; null when he is not one (or not signed in). */
export function ownCompany(p: InvitePreview): string | null {
  return p.state === "accepted" || p.state === "open" ? p.companyId ?? null : null;
}

/** Where he lands: his company, at his one branch when he has one. */
export function joinedHref(d: { company_id: string; branch_id?: string | null }): string {
  return d.branch_id ? `/${d.company_id}?branch=${d.branch_id}` : `/${d.company_id}`;
}
