// Pure rules of «how far did he get?» on the members page (T010): one state for an invitation, one line for a member.
import type { InviteProgress, MemberEntry } from "@/types/platform";

/** The keys of settings.members.progress. */
export type InviteState = "sent" | "failed" | "opened" | "signup" | "confirmed" | "expired" | "unsent" | "capped" | "sentCapped";

/**
 * The one state of an invitation not accepted yet, and when it came to it: the furthest step he reached. An invitation whose seven days passed says so
 * whatever came before it. A failed e-mail is no longer news once he opened the link (it reached him another way).
 * `sentCapped`: the e-mail of this link went and was the last of the day for this address: «resend» would be refused, so the hint names the other way.
 */
export function inviteState(i: InviteProgress, createdAt: string | null = null): { state: InviteState; at: string | null } {
  if (i.expired) return { state: "expired", at: i.expiresAt };
  if (i.provedAt) return { state: "confirmed", at: i.provedAt };
  if (i.codeAt) return { state: "signup", at: i.codeAt };
  if (i.openedAt) return { state: "opened", at: i.openedAt };
  if (i.emailStatus === "failed" && !i.capped) return { state: "failed", at: i.emailAt };
  if (i.emailStatus === "sent") return { state: i.capped ? "sentCapped" : "sent", at: i.emailAt };
  if (i.capped) return { state: "capped", at: null };
  return { state: "unsent", at: createdAt };
}

export const stateTone = (s: InviteState): "posted" | "draft" | "cancelled" | "neutral" =>
  s === "expired" || s === "failed" || s === "capped" ? "cancelled" : s === "opened" || s === "signup" || s === "confirmed" ? "posted" : s === "sent" || s === "sentCapped" ? "neutral" : "draft";

/** What a member's row says of his entry: when he accepted (null: not by an invitation, or before this was kept), and his last sign-in or that he has not come in. */
export function memberEntry(e: MemberEntry | undefined): { acceptedAt: string | null; notEntered: boolean; lastSignInAt: string | null } {
  if (!e) return { acceptedAt: null, notEntered: false, lastSignInAt: null };
  const notEntered = e.acceptedAt !== null && e.firstSeenAt === null;
  return { acceptedAt: e.acceptedAt, notEntered, lastSignInAt: notEntered ? null : e.lastSignInAt };
}
