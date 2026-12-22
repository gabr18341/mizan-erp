// What an earlier press whose answer was lost left on the server, and what the form is told about it. The rule for every form that
// creates a record: a lost answer never becomes a second record, and a changed form is never answered with the earlier record.
import { fail } from "./result";
import type { ActionResult } from "./result";
import type { Json } from "@/types/database";

/** The record an earlier press made: its number (or name, for a record without one) and where it stands now. */
export type Recorded = { id: string; label: string | null; status: string };
/** The names a create was sent with before its answer was lost (its RPC takes no request id), and how long ago the first was sent. */
export type Earlier = { names: string[]; agoMs: number };

const detailOf = (r: { ok: boolean; detail?: unknown }) => (r.detail && typeof r.detail === "object" ? (r.detail as Record<string, unknown>) : {});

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

/** A conflict with the document it is about, so the form can name it. A failed read changes nothing: the refusal alone is still true. */
export async function nameRecorded<T>(res: ActionResult<T>, read: () => Promise<Recorded | null>): Promise<ActionResult<T>> {
  if (res.ok || !requestConflict(res)) return res;
  let recorded: Recorded | null = null;
  try { recorded = await read(); } catch { /* said without its number */ }
  return recorded ? fail(res.code, { ...detailOf(res), recorded }) : res;
}

/**
 * A create whose RPC takes no request id: after a lost answer, the record that press made is looked for first and named, and nothing is
 * created. A failed look-up throws (the press is «no answer» again): never a second record because the first could not be read.
 */
export async function unlessMade<T>(earlier: Earlier | undefined, read: (e: Earlier) => Promise<Recorded | null>, save: () => Promise<ActionResult<T>>): Promise<ActionResult<T>> {
  const recorded = earlier ? await read(earlier) : null;
  return recorded ? fail("DUPLICATE", { field: "earlier", recorded }) : save();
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
 */
export async function saveOneDraft(o: {
  draftId?: string;
  save: (draftId?: string) => Promise<ActionResult<Json>>;
  byRequest: () => Promise<Recorded | null>;
  stored: (id: string) => Promise<Stored | null>;
}): Promise<OneDraft> {
  let res = await o.save(o.draftId);
  let id = o.draftId;
  let status = res.ok ? (res.data as { status?: string } | null)?.status ?? "draft" : null;
  if (!id) {
    const found = res.ok ? (res.data as { id: string; replayed?: boolean }) : null;
    if (res.ok && !found?.replayed) return { saved: res.data };
    if (!found && !requestConflict(res)) return { refused: refusal(res) };
    id = found?.id ?? (await o.byRequest())?.id;
    if (!id) return { refused: refusal(res) };
    if (status === null || status === "draft") {
      res = await o.save(id);
      status = res.ok ? (res.data as { status?: string } | null)?.status ?? "draft" : null;
    }
  }
  if (res.ok && status === "draft") return { saved: res.data };
  if (!res.ok && res.code !== "DOCUMENT_NOT_DRAFT") return { refused: refusal(res, { draftId: id }) };
  return alreadyDone(id, o.stored, res);
}

/** The document is no longer a draft: the caller's own success, or a refusal that names it. */
export async function alreadyDone(id: string, stored: (id: string) => Promise<Stored | null>, res: ActionResult<unknown>): Promise<{ posted: Stored } | { refused: ActionResult<never> }> {
  const was = await stored(id);
  if (!was || was.status === "draft") return { refused: refusal(res, { draftId: id }) };
  if (was.status === "posted" && was.mine && was.same) return { posted: was };
  return { refused: fail("DOCUMENT_NOT_DRAFT", { status: was.status, by: was.mine ? "changed" : "other", recorded: { id, label: was.number, status: was.status } satisfies Recorded }) };
}
