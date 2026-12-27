// What every export route shares (T007 Tasks 14 and 15): the refusals, the day on the file name and the gate that runs before any read.
// A route reads through the SAME service call as its page; this file only answers who may ask and with what.
import { filterDate } from "@/lib/inventory/reports";

/** A translator as the table builders take it: a key and its values, resolved by the route in the page's language; `has` asks if a key exists. */
export type Tr = { (key: string, values?: Record<string, string | number>): string; has: (key: string) => boolean };
/** Lets a namespaced next-intl translator (typed keys) be passed as a plain `Tr`. */
export const loose = (t: { (key: never, values?: never): string; has: (key: never) => boolean }): Tr =>
  Object.assign((key: string, values?: Record<string, string | number>) => t(key as never, values as never), { has: (key: string) => t.has(key as never) });

const PRIVATE = { "Cache-Control": "private, no-store" };
const COMPANY_TZ = "Africa/Khartoum";
export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** The company's day (Khartoum), ISO: the date on the file name. */
export const companyToday = (now: Date = new Date()) => new Intl.DateTimeFormat("en-CA", { timeZone: COMPANY_TZ }).format(now);

/** A JSON refusal, never cached. */
export const refuse = (status: number, code: string, detail?: unknown) =>
  Response.json({ ok: false, code, ...(detail === undefined ? {} : { detail }) }, { status, headers: PRIVATE });

/** 400 VALIDATION_FAILED naming each bad field, as the inventory export does. */
export const refuseFields = (errors: Record<string, string>) =>
  refuse(400, "VALIDATION_FAILED", { errors: Object.entries(errors).map(([field, code]) => ({ field, code })) });

/** The status of an RPC refusal: a permission or membership refusal is 403, the rate limit 429, a missing document 404, the rest 400. */
export const statusOfCode = (code: string) =>
  code === "INSUFFICIENT_PERMISSION" || code === "NOT_A_MEMBER" ? 403 : code === "RATE_LIMITED" ? 429 : code === "NOT_FOUND" ? 404 : 400;

/** The refusal an RPC gave (`{ok:false, code, detail?}`) passed on with its status. */
export const refuseResult = (r: { code: string; detail?: unknown }) => refuse(statusOfCode(r.code), r.code, r.detail);

/** A date filter that is present must be a day: a hand-edited address is refused instead of exporting another period. */
export function dayParam(sp: URLSearchParams, key: string, errors: Record<string, string>): string | undefined {
  const v = sp.get(key);
  if (v === null || v === "") return undefined;
  // ISO only: a page's links carry the normalised day, so another spelling is a hand-edited address
  if (filterDate(v) !== v) { errors[key] = "invalid"; return undefined; }
  return v;
}

/**
 * The gate before any read: a valid company id, a session, a membership with the page's own permission. The refusals are the
 * inventory export's: 400 VALIDATION_FAILED, 401 NOT_AUTHENTICATED, 403 NOT_A_MEMBER (not a member, or without the page's right).
 */
export async function exportGate<S>(companyId: string, who: {
  userId: () => Promise<string | null | undefined>;
  shell: (companyId: string) => Promise<S | null>;
  allowed: (shell: S) => boolean;
}): Promise<{ shell: S; refusal?: undefined } | { shell?: undefined; refusal: Response }> {
  if (!UUID.test(companyId)) return { refusal: refuse(400, "VALIDATION_FAILED") };
  if (!(await who.userId())) return { refusal: refuse(401, "NOT_AUTHENTICATED") };
  const shell = await who.shell(companyId);
  if (!shell || !who.allowed(shell)) return { refusal: refuse(403, "NOT_A_MEMBER") };
  return { shell };
}
