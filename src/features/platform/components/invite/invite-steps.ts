// Pure rules of the invitation page (T010): which step a person sees, from what the link says (member_invite_preview) and what this tab remembers.
import type { ActionResult } from "@/lib/actions/result";
import type { InvitePreview } from "@/types/platform";

export type OpenInvite = Extract<InvitePreview, { state: "open" }>;

/**
 * send: one button, «send me the code», the same for everybody (the link does not know, and does not say, whether the address has an account). code: the code of the
 * message. twoStep: the authenticator's code, where the account has one. details: the mailbox is proved and the account has no password yet: his name and one.
 * password: it has one: he chooses a new one in its place. ready: his password was set in this session already (a try that stopped half way, or he came by «forgot your
 * password»): one button. Before he joins the account is signed out everywhere else.
 * other: another account is open here. member: in already.
 */
export type InviteStep = "send" | "code" | "details" | "password" | "ready" | "twoStep" | "other" | "member";

/** `codeSent`: this tab asked for a code for this e-mail within the hour. */
export function inviteStep(p: OpenInvite, ctx: { codeSent: boolean }): InviteStep {
  if (p.viewer === "member" || p.viewer === "other") return p.viewer;
  if (p.viewer === "invited" && p.proved) return p.passwordFresh ? "ready" : p.hasPassword ? "password" : "details";
  return ctx.codeSent ? "code" : "send";
}

/** The company a member is led to, whatever the link's state says beside it; null when he is not one (or not signed in). */
export function ownCompany(p: InvitePreview): string | null {
  return p.state === "accepted" || p.state === "open" ? p.companyId ?? null : null;
}

/** Where he lands: his company, at his one branch when he has one. */
export function joinedHref(d: { company_id: string; branch_id?: string | null }): string {
  return d.branch_id ? `/${d.company_id}?branch=${d.branch_id}` : `/${d.company_id}`;
}

/** What a door of the invitation still asks for (private.require_mailbox_proof); null: it refused for another reason. */
export function stillAsked(res: ActionResult<unknown> | undefined): "code" | "password" | "others" | null {
  if (!res || res.ok || res.code !== "VALIDATION_FAILED") return null;
  const e = (res.detail as { errors?: { field?: string; code?: string }[] } | undefined)?.errors?.[0];
  return e?.field === "mailbox" ? "code" : e?.field === "password" && e.code === "unchanged" ? "password" : e?.field === "session" ? "others" : null;
}

/** Set by the page that joined, read once by the company's first page: the password of this account is from now on the one he has just chosen. */
export const JOINED_KEY = "mizan:joined";
