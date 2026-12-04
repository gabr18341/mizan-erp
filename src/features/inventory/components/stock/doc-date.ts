// The document date of a stock document (owner decision O32): a voucher, a write-off or a transfer may carry a past date. Pure rules,
// shared by the three editors and the receive dialog. The date is always an ISO day (yyyy-mm-dd) in the company's calendar; "" = none.
//
// What is sent (the decision): ONLY a past date. Today, empty or an unfinished entry are left out, because the database reads «no date»
// as «the day it is posted / sent / received»: a draft saved today and posted tomorrow then posts tomorrow, as it did before this
// field existed, instead of silently keeping the day it was typed. An edit of a draft whose stored date is in the past sends it again
// (an edit without it clears it, by the contract).

const ISO_DAY = /^\d{4}-\d{2}-\d{2}$/;

/** True for a real-looking ISO day before `today` (ISO days compare as text). */
export const isPastDay = (date: string, today: string): boolean => ISO_DAY.test(date) && ISO_DAY.test(today) && date < today;

/** The `doc_date` of a save or receive payload: the date only when it is in the past, else undefined (the key is left out). */
export const docDatePayload = (date: string, today: string): string | undefined => (isPastDay(date, today) ? date : undefined);

/**
 * The date a draft's signature holds: a past date, else "". A draft saved without a date and the same screen after the field filled
 * itself with today are the same content, so the fill is never an «unsaved change».
 */
export const docDateSignature = (date: string, today: string): string => docDatePayload(date, today) ?? "";

/** What the field starts with: the stored date; "" for a draft without one (the field then fills itself with today). */
export const initialDocDate = (stored: string | null | undefined): string => (stored && ISO_DAY.test(stored) ? stored : "");

/**
 * The earliest date the receive dialog accepts: the send date (the database refuses a receipt before the send, `before_send`). An
 * unknown send date gives no limit.
 */
export const receiveMin = (sendDate: string | null | undefined): string | undefined => (sendDate && ISO_DAY.test(sendDate) ? sendDate : undefined);

/** The (field.code) pairs of `doc_date` that have their own sentence under errors.fieldAt (both languages are tested). */
export const DOC_DATE_ERRORS: readonly string[] = ["future", "invalid", "before_send", "before_original"];
/** The sentence of a closed period that names the date (errors.periodClosedOn); the generic PERIOD_CLOSED says «choose a date», which a dialog without a date field cannot offer. */
export const PERIOD_CLOSED_ON = "periodClosedOn";
