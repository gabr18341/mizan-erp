// «سجل التدقيق» (nav N4b item 10): the audit log read through public.audit_log_list (audit.view; latest body 20270128000002: one item per operation, and what
// the reader may not see left out). The page's filters are GET parameters; this module turns them into the RPC's filters (a day in the company's zone → an
// instant) and pages by the RPC's cursor. The words of an operation: operations.ts. Pure.
import { filterDate } from "@/lib/inventory/reports";
import { operationOf } from "./operations";
import type { Operation } from "./operations";

/** 50 operations a page (the RPC's default) */
export const AUDIT_PAGE = 50;

export type AuditForm = { table: string; number: string; user: string; from: string; to: string };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const NAME = /^[a-z_][a-z0-9_]{0,62}$/;

const one = (v: string | string[] | undefined): string => (Array.isArray(v) ? v[0] ?? "" : v ?? "").trim();

/** The UTC instant of a day's local midnight in `timeZone` (plus `addDays`). */
export function zonedMidnight(day: string, timeZone: string, addDays = 0): string {
  const [y, m, d] = day.split("-").map(Number);
  const guess = Date.UTC(y, m - 1, d + addDays);
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-GB", {
    timeZone, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23",
  }).formatToParts(new Date(guess)).map((x) => [x.type, x.value]));
  const asLocal = Date.UTC(Number(p.year), Number(p.month) - 1, Number(p.day), Number(p.hour), Number(p.minute), Number(p.second));
  return new Date(guess - (asLocal - guess)).toISOString();
}

/**
 * The page's GET parameters as audit_log_list filters. A malformed value is dropped and named in `invalid` (the form says so), never
 * sent: the RPC would refuse the whole read. `to` is inclusive of its day (up to the next local midnight, exclusive by a millisecond).
 *
 * A date is read as the reports read theirs (filterDate: ISO or day/month/year, Arabic digits too: DateFilter submits the text of its field). In `form` a
 * date is its ISO day, or the text as typed when it is not one. `inverted`: the start is after the end; the reports refuse that, and so does this page (it reads nothing).
 */
export function auditFilters(sp: Record<string, string | string[] | undefined>, timeZone: string): {
  filters: Record<string, unknown>; form: AuditForm; invalid: (keyof AuditForm)[]; inverted: boolean;
} {
  const form: AuditForm = { table: one(sp.table), number: one(sp.number), user: one(sp.user), from: one(sp.from), to: one(sp.to) };
  const filters: Record<string, unknown> = { view: "operations", limit: AUDIT_PAGE };
  const invalid: (keyof AuditForm)[] = [];
  const take = (ok: boolean, key: keyof AuditForm, set: () => void) => {
    if (ok) set();
    else invalid.push(key);
  };
  if (form.table) take(NAME.test(form.table), "table", () => { filters.table_name = form.table; });
  // a number typed with Arabic digits is the stored one
  if (form.number) take(form.number.length <= 60, "number", () => { filters.number = form.number.replace(/[\u0660-\u0669\u06f0-\u06f9]/g, (d) => String(d.charCodeAt(0) & 15)); });
  if (form.user) take(UUID.test(form.user), "user", () => { filters.user_id = form.user; });
  const day = (key: "from" | "to"): string | null => {
    const d = form[key] ? filterDate(form[key]) : undefined;
    if (d === null) invalid.push(key);
    else if (d) form[key] = d;
    return d ?? null;
  };
  const from = day("from");
  const to = day("to");
  if (from) filters.from = zonedMidnight(from, timeZone);
  // the last microsecond of the day (occurred_at keeps microseconds; the RPC's bound is inclusive): round 1, minor 7
  if (to) filters.to = new Date(Date.parse(zonedMidnight(to, timeZone, 1)) - 1).toISOString().replace(/\.(\d{3})Z$/, ".$1999Z");
  const at = one(sp.before_at);
  const id = one(sp.before_id);
  if (at && /^\d+$/.test(id) && !Number.isNaN(Date.parse(at))) filters.cursor = { occurred_at: at, id: Number(id) };
  return { filters, form, invalid, inverted: !!from && !!to && from > to };
}

/** audit_log_list's answer: its operations and the next page's cursor */
export function auditPage(raw: unknown): { operations: Operation[]; next: { occurredAt: string; id: number } | null } {
  const r = (raw ?? {}) as { items?: unknown; next_cursor?: { occurred_at?: unknown; id?: unknown } | null };
  const items = Array.isArray(r.items) ? r.items.filter((x): x is Record<string, unknown> => !!x && typeof x === "object") : [];
  return {
    operations: items.map(operationOf),
    next: r.next_cursor && typeof r.next_cursor.occurred_at === "string" && r.next_cursor.id !== undefined
      ? { occurredAt: r.next_cursor.occurred_at, id: Number(r.next_cursor.id) } : null,
  };
}

/** The page's address with the same filters and a cursor (null = the first page). */
export function auditHref(base: string, form: AuditForm, cursor: { occurredAt: string; id: number } | null): string {
  const q = new URLSearchParams();
  for (const [k, v] of Object.entries(form)) if (v) q.set(k, v);
  if (cursor) {
    q.set("before_at", cursor.occurredAt);
    q.set("before_id", String(cursor.id));
  }
  const s = q.toString();
  return s ? `${base}?${s}` : base;
}
