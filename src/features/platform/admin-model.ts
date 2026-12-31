// The platform panel's pure rules (/admin): which tab and page the address asks for, where each company stands, and what is about to end.
import { subscriptionState } from "@/features/billing/price-model";
import type { SubState } from "@/features/billing/price-model";
import { COMPANY_TZ, endDay, todayIso } from "@/lib/date/dates";
import type { AdminCompanyRow } from "@/types/platform";

export const ADMIN_TABS = ["overview", "companies", "requests", "credits", "plans", "settings"] as const;
export type AdminTab = (typeof ADMIN_TABS)[number];
export const COMPANY_STATES = ["active", "trial", "grace", "read_only", "suspended"] as const satisfies readonly SubState[];
/** what the list can be filtered by: one state, or `late` = past its end and not stopped (the overview's card counts the same) */
export type CompanyFilter = SubState | "late";
const COMPANY_FILTERS = [...COMPANY_STATES, "late"] as const satisfies readonly CompanyFilter[];
export const inFilter = (c: Pick<AdminCompany, "state">, f: CompanyFilter | null): boolean =>
  f === null || (f === "late" ? c.state === "grace" || c.state === "read_only" : c.state === f);
export const REQUEST_FILTERS = ["pending", "approved", "rejected", "all"] as const;
export type RequestFilter = (typeof REQUEST_FILTERS)[number];
export const COMPANIES_PER_PAGE = 50;
export const REQUESTS_PER_PAGE = 20;

type Params = Record<string, string | string[] | undefined>;
const one = (v: string | string[] | undefined): string => (Array.isArray(v) ? v[0] : v) ?? "";
const oneOf = <T extends string>(v: string, all: readonly T[]): T | null => (all as readonly string[]).includes(v) ? (v as T) : null;

export type AdminView = { tab: AdminTab; q: string; state: CompanyFilter | null; requests: RequestFilter; page: number };

/** What the address asks for; anything it cannot be is the default, never an error. */
export function adminView(params: Params): AdminView {
  const page = one(params.page);
  return {
    tab: oneOf(one(params.tab), ADMIN_TABS) ?? "overview",
    q: one(params.q).trim().slice(0, 100),
    state: oneOf(one(params.state), COMPANY_FILTERS),
    requests: oneOf(one(params.status), REQUEST_FILTERS) ?? "pending",
    page: /^[1-9]\d{0,3}$/.test(page) ? Number(page) : 1,
  };
}

/** The address of a view: only what is not the default is written. */
export function adminHref(tab: AdminTab, v: { q?: string; state?: CompanyFilter | null; requests?: RequestFilter; page?: number } = {}, base = "/admin"): string {
  const p = new URLSearchParams();
  if (tab !== "overview") p.set("tab", tab);
  if (v.q) p.set("q", v.q);
  if (v.state) p.set("state", v.state);
  if (v.requests && v.requests !== "pending") p.set("status", v.requests);
  if (v.page && v.page > 1) p.set("page", String(v.page));
  const s = p.toString();
  return s ? `${base}?${s}` : base;
}

export type AdminCompany = AdminCompanyRow & {
  /** where it stands now: the stored status stays «active» or «trial» after the end, so the date decides (as subscription_overview does) */
  state: SubState;
  endsAt: string | null;
  /** whole days to the end by the Khartoum calendar: 0 = today, below 0 = it ended */
  daysLeft: number | null;
  /** the end has passed: one that ended earlier today is 0 days away, as one that ends tonight is */
  ended: boolean;
};

const dayNumber = (iso: string) => Date.parse(`${iso}T00:00:00Z`) / 86_400_000;

export function toAdminCompany(c: AdminCompanyRow, now: number): AdminCompany {
  const endsAt = (c.status === "trial" ? c.trialEndsAt : c.subscriptionEndsAt ?? c.trialEndsAt) ?? null;
  if (!endsAt) return { ...c, state: c.status === "past_due" ? "grace" : c.status, endsAt: null, daysLeft: null, ended: false };
  return {
    ...c, endsAt,
    state: subscriptionState({ status: c.status, trialEndsAt: endsAt, subscriptionEndsAt: c.subscriptionEndsAt }, now).state,
    daysLeft: dayNumber(endDay(endsAt)) - dayNumber(todayIso(COMPANY_TZ, new Date(now))),
    ended: Date.parse(endsAt) <= now,
  };
}

/** How far the end is, as a row says it: `ended` or `endsIn` so many days, and the colour. */
export function leftOf(c: Pick<AdminCompany, "daysLeft" | "ended">): { key: "ended" | "endsIn"; days: number; tone?: "soon" | "over" } | null {
  if (c.daysLeft === null) return null;
  if (c.ended) return { key: "ended", days: Math.abs(c.daysLeft), tone: "over" };
  return { key: "endsIn", days: c.daysLeft, tone: c.daysLeft <= 7 ? "soon" : undefined };
}

/** The companies whose name holds what was typed. */
export function searchCompanies(companies: AdminCompany[], q: string): AdminCompany[] {
  const want = q.toLocaleLowerCase();
  return want ? companies.filter((c) => c.name.toLocaleLowerCase().includes(want)) : companies;
}

/** One page of a list already read, and whether another follows. A page past the end (its last row was just decided) is the last one that has rows. */
export function pageOf<T>(all: T[], asked: number, size: number): { items: T[]; page: number; more: boolean } {
  const page = Math.min(asked, Math.max(1, Math.ceil(all.length / size)));
  return { items: all.slice((page - 1) * size, page * size), page, more: all.length > page * size };
}

/** The one action a row leads with. The RPC refuses to extend a company without a plan, and an extension leaves a suspended one suspended. */
export const mainAction = (c: Pick<AdminCompany, "state" | "planCode">): "activate" | "extend" =>
  (c.planCode && c.state !== "suspended" && c.state !== "trial" ? "extend" : "activate");

export type AdminOverview = { total: number; counts: Record<SubState, number>; endingWeek: number; trialsEndingWeek: number; ending: AdminCompany[] };

/** Counts by where each company stands, and what ends within 30 days (or ended and is still in its grace), the nearest first. */
export function adminOverviewOf(companies: AdminCompany[]): AdminOverview {
  const counts: Record<SubState, number> = { active: 0, trial: 0, grace: 0, read_only: 0, suspended: 0 };
  for (const c of companies) counts[c.state]++;
  const running = companies.filter((c) => (c.state === "active" || c.state === "trial") && c.daysLeft !== null);
  const week = running.filter((c) => c.daysLeft! <= 7);
  return {
    total: companies.length, counts,
    endingWeek: week.length,
    trialsEndingWeek: week.filter((c) => c.state === "trial").length,
    ending: [...running.filter((c) => c.daysLeft! <= 30), ...companies.filter((c) => c.state === "grace")]
      .sort((a, b) => (a.daysLeft ?? 0) - (b.daysLeft ?? 0) || a.name.localeCompare(b.name, "ar")),
  };
}

/** The end an extension gives: from the end (or `now`, the server's clock as the page was read, when it passed), by the calendar month, a short month's last day kept (PostgreSQL). */
export function extendedEnd(endsAt: string | null, months: number, now: number): string | null {
  if (!Number.isInteger(months) || months < 1 || months > 36) return null;
  const start = new Date(Math.max(endsAt ? Date.parse(endsAt) : now, now));
  const end = new Date(start);
  end.setUTCDate(1);
  end.setUTCMonth(start.getUTCMonth() + months);
  end.setUTCDate(Math.min(start.getUTCDate(), new Date(Date.UTC(end.getUTCFullYear(), end.getUTCMonth() + 1, 0)).getUTCDate()));
  return end.toISOString();
}
