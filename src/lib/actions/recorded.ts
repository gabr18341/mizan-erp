// What an earlier press whose answer was lost left on the server, and what the form is told about it. The rule for every form that
// creates a record: a lost answer never becomes a second record, and a changed form is never answered with the earlier record.
import { fail, ok } from "./result";
import type { ActionResult } from "./result";
import type { Json } from "@/types/database";

/** The record an earlier press made: its number (or name, for a record without one) and where it stands now. */
export type Recorded = { id: string; label: string | null; status: string };
/**
 * What a create whose RPC takes no request id was sent with before an answer was lost: the names, how long ago the first was sent, the name on
 * the screen now; `same`: nothing was changed since; `known`: records of his the form knew before the first lost press, which that press did not make.
 */
export type Earlier = { names: string[]; agoMs: number; name?: string; same?: boolean; known?: string[] };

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

/** The draft a refusal keeps for the form: its next press saves onto it. */
export function draftOf(r: { ok: boolean; detail?: unknown } | undefined): string | undefined {
  const id = r && !r.ok ? detailOf(r).draftId : undefined;
  return typeof id === "string" ? id : undefined;
}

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

/** How a table keeps its records, for unlessMade. */
export type Kept<T> = {
  /** the database allows one record of a name (or code): another press under it adds nothing */
  unique?: boolean;
  /** a save under a name that is there replaces it (a plan's code, a salary's date): an unchanged press may simply be sent again */
  replaces?: boolean;
  /** always named, never answered as recorded: a wrong «recorded» costs more than a question (an addition to a payslip) */
  ask?: boolean;
  /** the answer of an unchanged press, when its form needs more than the id */
  again?: (was: Recorded) => Promise<ActionResult<T>>;
};

/**
 * A create whose RPC takes no request id: after a lost answer, the record that press made is looked for first. Nothing changed since: that
 * record is this press's success. Changed: it is named, with what another press does (`made` adds one, `taken` cannot, `replaces`), and nothing
 * is created. A failed look-up throws (the press is «no answer» again): never a second record because the first could not be read.
 */
export async function unlessMade<T>(earlier: Earlier | undefined, read: (e: Earlier) => Promise<Recorded | null>, save: () => Promise<ActionResult<T>>, kept: Kept<T> = {}): Promise<ActionResult<T>> {
  if (!earlier || (earlier.same && kept.replaces)) return save();
  const was = await read(earlier);
  if (!was) return save();
  if (earlier.same && !kept.ask) return kept.again ? kept.again(was) : ok({ id: was.id, replayed: true } as T);
  const itself = (earlier.name ?? "").trim().toLowerCase() === (was.label ?? "").trim().toLowerCase();
  return fail("DUPLICATE", { field: "earlier", recorded: { ...was, status: itself && kept.replaces ? "replaces" : itself && kept.unique ? "taken" : "made" } satisfies Recorded });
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
 * - A colleague changed that draft: refused once and named, with its id; sent again with that id, the screen's content takes its place.
 * - It is of a type the RPC does not let change (a voucher's): `left` names it, and the form sends its content under a new request id.
 */
export async function saveOneDraft(o: {
  draftId?: string;
  save: (draftId?: string) => Promise<ActionResult<Json>>;
  byRequest: () => Promise<Recorded | null>;
  stored: (id: string) => Promise<Stored | null>;
  /** the draft when someone else changed it last (changedByOther) */
  others: (id: string) => Promise<Recorded | null>;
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
      const his = await o.others(id);
      if (his) return { refused: colleagues(his) };
      res = await o.save(id);
      if (typeKept(res)) return { refused: fail("VALIDATION_FAILED", { ...detailOf(res), left: id }) };
      status = res.ok ? (res.data as { status?: string } | null)?.status ?? "draft" : null;
    }
  }
  if (res.ok && status === "draft") return { saved: res.data };
  if (!res.ok && res.code !== "DOCUMENT_NOT_DRAFT") return { refused: refusal(res, { draftId: id }) };
  return alreadyDone(id, o.stored, res);
}

/** A draft of this form's request id that a colleague changed: nothing written; `draftId` lets the next press put the screen's content in its place. */
export const colleagues = (his: Recorded): ActionResult<never> => fail("DUPLICATE", { field: "draft", draftId: his.id, recorded: { ...his, status: "colleague" } satisfies Recorded });
const typeKept = (r: ActionResult<unknown>) => !r.ok && Array.isArray(detailOf(r).errors) && (detailOf(r).errors as { field?: string; code?: string }[]).some((e) => e?.field === "type" && e.code === "immutable");

/** The document is no longer a draft: the caller's own success, or a refusal that names it. */
export async function alreadyDone(id: string, stored: (id: string) => Promise<Stored | null>, res: ActionResult<unknown>): Promise<{ posted: Stored } | { refused: ActionResult<never> }> {
  const was = await stored(id);
  if (!was) {
    // recorded, and not his to read (an entry on a cost account): said without its number, and settled
    const status = String((res.ok ? (res.data as { status?: string } | null) : detailOf(res))?.status ?? "posted");
    return { refused: fail("DOCUMENT_NOT_DRAFT", { status, recorded: { id, label: null, status: ENDED.includes(status) ? status : "hidden" } satisfies Recorded }) };
  }
  if (was.status === "draft") return { refused: refusal(res, { draftId: id }) };
  if (was.status === "posted" && was.mine && was.same) return { posted: was };
  return { refused: fail("DOCUMENT_NOT_DRAFT", { status: was.status, by: was.mine ? "changed" : "other", recorded: { id, label: was.number, status: was.status } satisfies Recorded }) };
}
