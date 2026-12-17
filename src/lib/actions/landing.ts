// T005 Task 14 (owner 2026-12-17): where "/" (the default landing after sign-in and after the two-step code) leads. Pure rules, no client,
// so a unit test reads them. An explicit safe `next` never comes here: the login form and /two-step go to it directly.
import { twoStepHref } from "./two-step";

/**
 * What the caller is, from his own answer to an admin_* RPC (admin_subscription_requests, limit 1). The RPC checks auth.uid() only and
 * answers, in this order: NOT_AUTHENTICATED, INSUFFICIENT_PERMISSION (not in platform_admins), MFA_REQUIRED (an admin below aal2;
 * migration 20270120000013). So the answer is about the caller and nobody else; any failure counts as "not an admin".
 */
export type AdminProbe = "admin" | "admin_two_step" | "none";

export function adminProbe(res: { ok: true } | { ok: false; code: string }): AdminProbe {
  if (res.ok) return "admin";
  return res.code === "MFA_REQUIRED" ? "admin_two_step" : "none";
}

/** A platform admin: the platform panel (through the code when needed). Anyone else: the first company, or onboarding (unchanged). */
export function landingPath(r: { admin: AdminProbe; firstCompanyId: string | null }): string {
  if (r.admin === "admin") return "/admin";
  if (r.admin === "admin_two_step") return twoStepHref("/admin");
  return r.firstCompanyId ? `/${r.firstCompanyId}` : "/onboarding";
}
