// What an answer says of a record made earlier, read by the forms: a file apart from recorded.ts, whose server half brings the list of error
// codes into every form's first load (the bundle budget).

/** The record an earlier press made: its number (or name, for a record without one) and where it stands now. */
export type Recorded = {
  id: string; label: string | null; status: string;
  /** what tells it from another of the same name, as it is stored (a phone, the item's name, an amount), and what it is of (a branch, a component, a parent, a role) */
  about?: string | null; of?: string | null;
  /** the whole record, where the form can take it (withRow) */
  row?: object;
};
/**
 * What an invite or a payroll run (their RPCs take no request id) was sent with before an answer was lost: the names, how long ago the first was sent;
 * `same`: nothing was changed since; `known`: records the form knows that press did not make.
 */
export type Earlier = { names: string[]; agoMs: number; same?: boolean; known?: string[] };

export const detailOf = (r: { ok: boolean; detail?: unknown }) => (r.detail && typeof r.detail === "object" ? (r.detail as Record<string, unknown>) : {});

/** The server's «this request id already made a document of other content». */
export function requestConflict(r: { ok: boolean; detail?: unknown } | undefined): boolean {
  if (!r || r.ok) return false;
  const errors = detailOf(r).errors;
  return Array.isArray(errors) && errors.some((e: { field?: string; code?: string }) => e?.field === "request_id" && e.code === "conflict");
}

/** The earlier record a refusal names, if it names one. */
export function recordedIn(r: { ok: boolean; detail?: unknown } | undefined): Recorded | null {
  if (!r || r.ok) return null;
  const x = detailOf(r).recorded as Recorded | undefined;
  return x && typeof x.id === "string" ? x : null;
}

/** The version of the draft a refusal keeps, as the server last told it: sent with the next save, so a colleague's change after it is refused. */
export function versionOf(r: { ok: boolean; detail?: unknown } | undefined): string | undefined {
  const v = r && !r.ok ? detailOf(r).version : undefined;
  return typeof v === "string" ? v : undefined;
}

/** The version to send with the next save, after this answer: the one it carries, or the one held while it is still about the same draft. */
export const nextVersion = (r: { ok: boolean; detail?: unknown } | undefined, draftId: string | null | undefined, held: string | undefined): string | undefined =>
  (draftOf(r) === undefined ? held : versionOf(r) ?? (draftOf(r) === draftId ? held : undefined));

/** The draft a refusal keeps for the form: its next press saves onto it. */
export function draftOf(r: { ok: boolean; detail?: unknown } | undefined): string | undefined {
  const id = r && !r.ok ? detailOf(r).draftId : undefined;
  return typeof id === "string" ? id : undefined;
}
