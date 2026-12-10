// «سجل التدقيق» (nav N4b item 10): the audit log read through public.audit_log_list (audit.view; latest body 20261218000005, which also
// hides cost-bearing rows from a reader without inventory.cost.view). The page's filters are GET parameters; this module turns them into
// the RPC's filters (a day in the company's zone → an instant), pages by the RPC's cursor, and says what a row changed. Pure.

/** 50 rows a page (the RPC's default) */
export const AUDIT_PAGE = 50;

export type AuditRow = {
  id: number; occurredAt: string; userId: string | null; memberId: string | null; action: string; table: string | null;
  recordId: string | null; documentNumber: string | null; changed: string[]; approvedBy: string | null;
};

export type AuditForm = { table: string; action: string; user: string; from: string; to: string };

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DAY = /^\d{4}-\d{2}-\d{2}$/;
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
 */
export function auditFilters(sp: Record<string, string | string[] | undefined>, timeZone: string): {
  filters: Record<string, unknown>; form: AuditForm; invalid: (keyof AuditForm)[];
} {
  const form: AuditForm = { table: one(sp.table), action: one(sp.action), user: one(sp.user), from: one(sp.from), to: one(sp.to) };
  const filters: Record<string, unknown> = { limit: AUDIT_PAGE };
  const invalid: (keyof AuditForm)[] = [];
  const take = (ok: boolean, key: keyof AuditForm, set: () => void) => {
    if (ok) set();
    else invalid.push(key);
  };
  if (form.table) take(NAME.test(form.table), "table", () => { filters.table_name = form.table; });
  if (form.action) take(NAME.test(form.action), "action", () => { filters.action = form.action; });
  if (form.user) take(UUID.test(form.user), "user", () => { filters.user_id = form.user; });
  if (form.from) take(DAY.test(form.from) && !Number.isNaN(Date.parse(form.from)), "from", () => { filters.from = zonedMidnight(form.from, timeZone); });
  if (form.to) {
    take(DAY.test(form.to) && !Number.isNaN(Date.parse(form.to)), "to", () => {
      // the last microsecond of the day (occurred_at keeps microseconds; the RPC's bound is inclusive): round 1, minor 7
      filters.to = new Date(Date.parse(zonedMidnight(form.to, timeZone, 1)) - 1).toISOString().replace(/\.(\d{3})Z$/, ".$1999Z");
    });
  }
  const at = one(sp.before_at);
  const id = one(sp.before_id);
  if (at && /^\d+$/.test(id) && !Number.isNaN(Date.parse(at))) filters.cursor = { occurred_at: at, id: Number(id) };
  return { filters, form, invalid };
}

/** The fields an update changed (keys whose old and new values differ), or the keys an insert / delete carried; bookkeeping keys left out. */
export function changedFields(oldData: unknown, newData: unknown): string[] {
  const o = oldData && typeof oldData === "object" && !Array.isArray(oldData) ? (oldData as Record<string, unknown>) : null;
  const n = newData && typeof newData === "object" && !Array.isArray(newData) ? (newData as Record<string, unknown>) : null;
  const skip = new Set(["id", "company_id", "created_at", "created_by", "updated_at", "updated_by"]);
  const keys = [...new Set([...Object.keys(o ?? {}), ...Object.keys(n ?? {})])].filter((k) => !skip.has(k));
  if (o && n) return keys.filter((k) => JSON.stringify(o[k]) !== JSON.stringify(n[k]));
  return keys;
}

/** audit_log_list's answer: its rows and the next page's cursor */
export function auditPage(raw: unknown): { rows: AuditRow[]; next: { occurredAt: string; id: number } | null } {
  const r = (raw ?? {}) as { items?: unknown; next_cursor?: { occurred_at?: unknown; id?: unknown } | null };
  const items = Array.isArray(r.items) ? r.items.filter((x): x is Record<string, unknown> => !!x && typeof x === "object") : [];
  const s = (v: unknown) => (typeof v === "string" ? v : null);
  return {
    rows: items.map((x) => ({
      id: Number(x.id), occurredAt: String(x.occurred_at), userId: s(x.user_id), memberId: s(x.member_id), action: String(x.action ?? ""),
      table: s(x.table_name), recordId: s(x.record_id), documentNumber: s(x.document_number), changed: changedFields(x.old_data, x.new_data),
      approvedBy: s(x.approved_by),
    })),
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
