// What an earlier press whose answer was lost left on the server, and what the form is told about it. The rule for every form that
// creates a record: a lost answer never becomes a second record, and a changed form is never answered with the earlier record.
import { detailOf, draftOf, nextVersion, recordedIn, requestConflict, versionOf } from "./recorded-read";
import type { Earlier, Recorded } from "./recorded-read";
import { fail } from "./result";
import type { ActionResult } from "./result";
import type { Json } from "@/types/database";

export { draftOf, nextVersion, recordedIn, requestConflict, versionOf };
export type { Earlier, Recorded };

/** Recorded, and not standing any more: never the success of a press. */
const ENDED = ["cancelled", "reversed", "undone", "rejected"];

/**
 * What a request id made, said truly: a conflict names its document; a replay of one cancelled, reversed, undone or rejected since is refused
 * and named (the RPCs give it back as recorded). A failed read leaves a conflict as it was, and throws for a replay: it cannot be called a success.
 */
export async function nameRecorded<T>(res: ActionResult<T>, read: () => Promise<Recorded | null>): Promise<ActionResult<T>> {
  if (res.ok) {
    const was = res.data as { replayed?: boolean; status?: string } | null;
    if (was?.replayed !== true || (was.status !== undefined && !ENDED.includes(was.status))) return res;
    const stored = (await read()) ?? { id: String((was as { id?: unknown }).id ?? ""), label: null, status: was.status ?? "posted" };
    return ENDED.includes(stored.status) ? fail("DUPLICATE", { field: "request_id", recorded: stored satisfies Recorded }) : res;
  }
  if (!requestConflict(res)) return res;
  let recorded: Recorded | null = null;
  try { recorded = await read(); } catch { /* said without its number */ }
  return recorded ? fail(res.code, { ...detailOf(res), recorded }) : res;
}

/** How a table keeps its records: what pressing again does with the one that was named. */
export type Kept = {
  /** the database allows one record of a name (or code): another press under it adds nothing */
  unique?: boolean;
  /** a save under a name that is there replaces it (a plan's code, a salary's date) */
  replaces?: boolean;
  /** whether what was named stands where this press would go; absent = it has the name on the screen */
  itself?: (was: Recorded) => boolean;
};
const sameName = (a?: string | null, b?: string | null) => (a ?? "").trim().toLowerCase() === (b ?? "").trim().toLowerCase();
/** What another press does: `made` adds one, `taken` cannot, `replaces`. */
const pressAgain = (was: Recorded, name: string | undefined, kept: Kept) => (!(kept.itself?.(was) ?? sameName(name, was.label)) ? "made" : kept.replaces ? "replaces" : kept.unique ? "taken" : "made");

/**
 * A create that carries a request id (create_requests, 20270122000007). The same press again is answered by the first: a success, `replayed`. Another
 * content under the id is the server's «conflict», with what it kept: the record is read by its id and NAMED, with what another press does, and nothing
 * is recorded. A record removed since (`gone`) is no success. A failed read leaves the conflict without its name.
 */
export async function nameKept<T>(res: ActionResult<T>, read: (id: string) => Promise<Recorded | null>, name?: string, kept: Kept = {}): Promise<ActionResult<T>> {
  if (res.ok) {
    const was = res.data as { gone?: boolean; adjustment_id?: string } | null;
    return was?.gone ? fail("DUPLICATE", { field: "request_id", recorded: { id: String(was.adjustment_id), label: null, status: "cancelled" } satisfies Recorded }) : res;
  }
  if (!requestConflict(res)) return res;
  const made = (detailOf(res).kept ?? {}) as { id?: string; adjustment_id?: string };
  // payroll_line_adjust keeps the run's own id beside the addition's
  const id = made.adjustment_id ?? made.id;
  const was = id ? await read(id).catch(() => null) : null;
  return was ? fail(res.code, { ...detailOf(res), recorded: { ...was, status: pressAgain(was, name, kept) } satisfies Recorded }) : res;
}

/**
 * An invite or a payroll run after a lost answer: what this member made lately under a name he sent is looked for first and NAMED, nothing is
 * created, and he decides: a name and a time do not prove that it is the lost press's. A failed look-up throws (the press is «no answer» again).
 */
export async function unlessMade<T>(earlier: Earlier | undefined, read: (e: Earlier) => Promise<Recorded | null>, save: () => Promise<ActionResult<T>>, itself: (was: Recorded) => boolean): Promise<ActionResult<T>> {
  const was = earlier ? await read(earlier) : null;
  return was ? fail("DUPLICATE", { field: "earlier", recorded: { ...was, status: itself(was) ? "taken" : "found" } satisfies Recorded }) : save();
}

/** The record found with its own row, for a dialog that offers to take it: his phone and currency, never what was typed. */
export async function withRow(found: Promise<Recorded | null>, read: (id: string) => Promise<object | null>): Promise<Recorded | null> {
  const was = await found;
  const row = was && (await read(was.id));
  return was && row ? { ...was, row } : was;
}

/** A document as it is stored: posted by the caller, and holding what the form sends? */
export type Stored = { id: string; number: string | null; status: string; mine: boolean; same: boolean };
export type OneDraft = { saved: Json } | { posted: Stored } | { refused: ActionResult<never> };
const refusal = (r: ActionResult<unknown>, more: object = {}): ActionResult<never> => (r.ok ? fail("UNKNOWN") : fail(r.code, { ...detailOf(r), ...more }));

/**
 * One document per form for the RPCs that save a draft and post it apart: the draft is found by its id, or by the form's request id, and
 * what is posted is what is on the screen.
 * - The request id finds a draft (the earlier save arrived, its post did not): the screen's content is saved onto THAT draft. Neither the
 *   server's hash nor its comparison is trusted for it: the hash is of the draft's first content, and notes are not compared.
 * - It is posted already: the caller's own document with the same content is his success; anything else is refused and named.
 * - A colleague changed that draft: refused once and named, with its id and version; sent again with them, the screen's content takes its place.
 *   The version goes with every save onto a draft and is compared under its lock (expected_updated_at): a change between the read and the save, or
 *   between the refusal and the next press, is refused the same way.
 * - It is of a type the RPC does not let change (a voucher's): `left` names it, and the form sends its content under a new request id.
 */
export async function saveOneDraft(o: {
  draftId?: string;
  /** the draft's version the form holds */
  version?: string;
  save: (draftId?: string, version?: string) => Promise<ActionResult<Json>>;
  byRequest: () => Promise<Recorded | null>;
  stored: (id: string) => Promise<Stored | null>;
  /** the draft as it stands: its version, and whether someone else changed it last (draftNow) */
  draft: (id: string) => Promise<DraftNow | null>;
}): Promise<OneDraft> {
  let res = await o.save(o.draftId, o.version);
  let id = o.draftId;
  let version = o.version;
  let status = res.ok ? (res.data as { status?: string } | null)?.status ?? "draft" : null;
  if (!id) {
    const found = res.ok ? (res.data as { id: string; replayed?: boolean }) : null;
    if (res.ok && !found?.replayed) return { saved: res.data };
    if (!found && !requestConflict(res)) return { refused: refusal(res) };
    id = found?.id ?? (await o.byRequest())?.id;
    if (!id) return { refused: refusal(res) };
    if (status === null || status === "draft") {
      const now = await o.draft(id);
      if (now?.other) return { refused: colleagues(id, now.version, now.number) };
      version = now?.version;
      res = await o.save(id, version);
      if (typeKept(res)) return { refused: fail("VALIDATION_FAILED", { ...detailOf(res), left: id }) };
      status = res.ok ? (res.data as { status?: string } | null)?.status ?? "draft" : null;
    }
  }
  if (res.ok && status === "draft") return { saved: res.data };
  const changed = changedVersion(res);
  if (changed) return { refused: colleagues(id, changed) };
  // with the version it was compared by: without it the next save onto this draft would not be compared, and a colleague's change be replaced unseen
  if (!res.ok && res.code !== "DOCUMENT_NOT_DRAFT") return { refused: refusal(res, { draftId: id, ...(version ? { version } : {}) }) };
  return alreadyDone(id, o.stored, res, version);
}

/** A draft: its version, and whether its last change is someone else's. */
export type DraftNow = { version: string; other: boolean; number: string | null };
/** The version now, when a save was refused because a colleague changed the draft since the version it was sent with. */
export function changedVersion(r: { ok: boolean; detail?: unknown }): string | null {
  const errors = r.ok ? null : detailOf(r).errors;
  const e = Array.isArray(errors) ? (errors as { field?: string; code?: string; updated_at?: string }[]).find((x) => x?.field === "expected_updated_at" && x.code === "changed") : null;
  return e?.updated_at ?? null;
}
/** A draft a colleague changed: nothing written; `draftId` and `version` let the next press put the screen's content in its place. */
export const colleagues = (id: string, version: string, number: string | null = null): ActionResult<never> =>
  fail("DUPLICATE", { field: "draft", draftId: id, version, recorded: { id, label: number, status: "colleague" } satisfies Recorded });
/** The keys of a save onto a draft: its id, and the version it is to be compared with. */
export const onDraft = (id?: string, version?: string): Record<string, string> => (id ? { id, ...(version ? { expected_updated_at: version } : {}) } : {});
/** The version a save answered with, for the form that keeps the draft. */
export const savedVersion = (data: unknown): { version?: string } => {
  const v = (data as { updated_at?: unknown } | null)?.updated_at;
  return typeof v === "string" ? { version: v } : {};
};
const typeKept = (r: ActionResult<unknown>) => !r.ok && Array.isArray(detailOf(r).errors) && (detailOf(r).errors as { field?: string; code?: string }[]).some((e) => e?.field === "type" && e.code === "immutable");

/** The document is no longer a draft: the caller's own success, or a refusal that names it. */
export async function alreadyDone(id: string, stored: (id: string) => Promise<Stored | null>, res: ActionResult<unknown>, version?: string): Promise<{ posted: Stored } | { refused: ActionResult<never> }> {
  const was = await stored(id);
  if (!was) {
    // recorded, and not his to read (an entry on a cost account): said without its number, and settled
    const status = String((res.ok ? (res.data as { status?: string } | null) : detailOf(res))?.status ?? "posted");
    return { refused: fail("DOCUMENT_NOT_DRAFT", { status, recorded: { id, label: null, status: ENDED.includes(status) ? status : "hidden" } satisfies Recorded }) };
  }
  if (was.status === "draft") return { refused: refusal(res, { draftId: id, ...(version ? { version } : {}) }) };
  if (was.status === "posted" && was.same) {
    // a colleague's with this very content IS this document: the form keeps its ids, so every further press is refused again
    return was.mine ? { posted: was } : { refused: fail("DOCUMENT_NOT_DRAFT", { status: was.status, by: "same", draftId: id, recorded: { id, label: was.number, status: was.status } satisfies Recorded }) };
  }
  return { refused: fail("DOCUMENT_NOT_DRAFT", { status: was.status, by: was.mine ? "changed" : "other", recorded: { id, label: was.number, status: was.status } satisfies Recorded }) };
}
