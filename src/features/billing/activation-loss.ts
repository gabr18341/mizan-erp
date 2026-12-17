// Task 10b fix round 1 (I1): what a manual «فعّل الاشتراك» (admin_subscription_activate) would throw away. That RPC resets the limits to the
// chosen plan's base and starts the period today (end = now + months), so paid add-ons and remaining paid time are lost. The /admin screen
// asks for a blocking confirmation when this returns something; the requests queue keeps them. Pure.

type Limits = { maxBranches: number; maxUsers: number | null; maxTerminals: number | null };
export type ActivationLoss = { branches: number; users: number | "unlimited"; terminals: number | "unlimited"; daysLeft: number };

const over = (company: number | null, plan: number | null): number | "unlimited" =>
  plan === null ? 0 : company === null ? "unlimited" : Math.max(0, company - plan);

/** null = nothing is lost; else the extra branches / users / terminals above the plan and the whole paid days left (status active). */
export function activationLoss(
  company: Limits & { status: string; subscriptionEndsAt: string | null },
  plan: Limits,
  now: number = Date.now(),
): ActivationLoss | null {
  const end = company.subscriptionEndsAt ? Date.parse(company.subscriptionEndsAt) : NaN;
  const daysLeft = company.status !== "trial" && end > now ? Math.floor((end - now) / 86_400_000) : 0;
  const loss = {
    branches: Math.max(0, company.maxBranches - plan.maxBranches),
    users: over(company.maxUsers, plan.maxUsers),
    terminals: over(company.maxTerminals, plan.maxTerminals),
    daysLeft,
  };
  return loss.branches === 0 && loss.users === 0 && loss.terminals === 0 && loss.daysLeft === 0 ? null : loss;
}
