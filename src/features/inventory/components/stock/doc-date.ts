// The document date of a stock document (owner decision O32): a voucher, a write-off or a transfer may carry a past date. Pure rules,
// shared by the three editors and the receive dialog. The date is always an ISO day (yyyy-mm-dd) in the company's calendar; "" = none.
//
// "Today" is ALWAYS the company's day as the SERVER computed it (companies.timezone) when it rendered the page, passed down as a
// parameter: the device's clock is never read, so a phone with a wrong clock cannot make a day look like today (or not).
//
// What is sent (the decision): every date that is not today. Today, empty or an unfinished entry are left out, because the database reads
// «no date» as «the day it is posted / sent / received»: a draft saved today and posted tomorrow then posts tomorrow, as it did before this
// field existed, instead of silently keeping the day it was typed. A day AFTER the server's today is sent too (the field refuses it
// first, but the rule never turns it into «today»), so the database answers `future` itself. An edit of a draft with a stored past date
// sends it again (an edit without it clears it, by the contract).
import { isoToDisplay } from "@/lib/date/dates";

const ISO_DAY = /^\d{4}-\d{2}-\d{2}$/;

/** True for a real-looking ISO day before `today` (ISO days compare as text). */
export const isPastDay = (date: string, today: string): boolean => ISO_DAY.test(date) && ISO_DAY.test(today) && date < today;

/** The `doc_date` of a save or receive payload: the date unless it is today (or none), else undefined (the key is left out). */
export const docDatePayload = (date: string, today: string): string | undefined => (ISO_DAY.test(date) && ISO_DAY.test(today) && date !== today ? date : undefined);

/**
 * The date a draft's signature holds: the date to be sent, else "". A draft saved without a date and the same screen after the field
 * filled itself with today are the same content, so the fill is never an «unsaved change».
 */
export const docDateSignature = (date: string, today: string): string => docDatePayload(date, today) ?? "";

/**
 * A tab left open past midnight: a field that only holds the day it filled itself with (`filledOn`, the company's day when it opened) moves
 * on with the company's day when a re-read brings a new one, so it never turns into a «past date» nobody chose. A day the person picked
 * (`filledOn` null) or any other value stays.
 */
export function followCompanyDay(docDate: string, filledOn: string | null, today: string): { docDate: string; filledOn: string | null } {
  if (filledOn !== null && docDate === filledOn && ISO_DAY.test(today) && today !== filledOn) return { docDate: today, filledOn: today };
  return { docDate, filledOn };
}

/** A receipt names its lines by the 1-based position in the lines it sent (not by the transfer's line number): the row at that position. */
export const rowAtPosition = <R extends { lineId: string }>(sent: { lineId: string }[], rows: R[], position: number): R | undefined =>
  rows.find((r) => r.lineId === sent[position - 1]?.lineId);

/** The stored date of a draft came back different from the one last seen (a save with another date): what was said about the old one is stale. */
export const storedDateChanged = (seen: string | null | undefined, now: string | null | undefined): boolean => (seen ?? null) !== (now ?? null);

/** The day after an ISO day (the first day a document may take after a count or opening date). */
export function nextDay(iso: string): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(iso);
  if (!m) return "";
  const d = new Date(Date.UTC(+m[1], +m[2] - 1, +m[3] + 1));
  return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, "0")}-${String(d.getUTCDate()).padStart(2, "0")}`;
}

/** What the field starts with: the stored date; "" for a draft without one (the field then fills itself with today). */
export const initialDocDate = (stored: string | null | undefined): string => (stored && ISO_DAY.test(stored) ? stored : "");

/**
 * The earliest date the receive dialog accepts: the send date (the database refuses a receipt before the send, `before_send`). An
 * unknown send date gives no limit.
 */
export const receiveMin = (sendDate: string | null | undefined): string | undefined => (sendDate && ISO_DAY.test(sendDate) ? sendDate : undefined);

/** The codes of `doc_date` that name the field alone and have their own sentence under errors.fieldAt (both languages are tested). */
export const DOC_DATE_ERRORS: readonly string[] = ["future", "invalid", "before_send", "before_original", "no_fiscal_period"];
/** The codes the database raises PER LINE at posting / sending / receiving (the date is on or before a posted count, or before the opening balance of the item). */
export const LINE_DATE_ERRORS: readonly string[] = ["before_count", "before_opening"];
export const isLineDateError = (field: unknown, code: unknown): boolean => field === "doc_date" && typeof code === "string" && LINE_DATE_ERRORS.includes(code);

/**
 * What a before_count / before_opening sentence needs besides the item: where the refusal comes from and the day to pick.
 * `today` = the company's day as the server computed it (a document is never dated after it); `warehouse` names a warehouse by its id.
 */
export type LineDateContext = { today?: string; warehouse?: (id: string) => string | undefined };

/**
 * The values of a before_count / before_opening sentence: the item, the count's number and date, the first allowed day (count date + 1,
 * never later than the company's day: when the count is today or yesterday the only day left is today, so `today` is "yes" and the
 * sentence says to date the document today), and the warehouse the refusal names (`named` "yes" only for the destination of an
 * auto-received send, which carries `warehouse_id`; otherwise the sentence says «this warehouse»).
 */
export function lineDateValues(e: Record<string, unknown>, item: string, ctx: LineDateContext = {}): Record<string, string> {
  const day = (v: unknown) => (typeof v === "string" ? isoToDisplay(v) : "");
  let next = typeof e.count_date === "string" ? nextDay(e.count_date) : typeof e.opening_date === "string" ? e.opening_date : "";
  let today = "no";
  if (typeof e.count_date === "string" && ISO_DAY.test(ctx.today ?? "") && ISO_DAY.test(next) && next >= (ctx.today as string)) { next = ctx.today as string; today = "yes"; }
  const named = typeof e.warehouse_id === "string" ? ctx.warehouse?.(e.warehouse_id) : undefined;
  return {
    item, count: e.count_number === undefined || e.count_number === null ? "" : String(e.count_number),
    date: day(e.count_date) || day(e.opening_date), next: day(next), today,
    named: named ? "yes" : "no", warehouse: named ?? "",
  };
}

/**
 * The sentences of a closed period that name the date: errors.periodClosedOn where the person can change the date (the editors, the
 * post / send / receive dialogs), errors.periodClosedDate where there is no date to change (counts, opening, cancel, reversal).
 */
export const PERIOD_CLOSED_ON = "periodClosedOn";
export const PERIOD_CLOSED_DATE = "periodClosedDate";

/**
 * The errors of an editor without the refusal of its date (the person changed the date, so the sentence about the old one is stale);
 * the banner goes too when it only repeated that sentence.
 */
export function withoutDateError<E extends { form: string | null; fields: Record<string, string> }>(e: E): E {
  const said = e.fields.doc_date;
  if (said === undefined) return e;
  const fields = Object.fromEntries(Object.entries(e.fields).filter(([k]) => k !== "doc_date"));
  return { ...e, fields, form: e.form === said ? null : e.form };
}
