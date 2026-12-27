// Pure rules of the stock document screens (T003 Task 9b). They decide what the SCREEN does (which lines are complete, whether to ask
// for a PIN, what to send); every rule of the documents themselves (stock, scope, versions, who may approve) stays the RPCs'.
// No float arithmetic: quantities are read with parseQuantity (R41a) and compared with compareDecimal.

import { compareDecimal } from "@/lib/money/decimal-sum";
import { parseQuantity } from "@/lib/money/numerals";
import type { QuantityProblem } from "@/lib/money/numerals";
import type { Me } from "@/types/stock";
import { docDateSignature } from "./doc-date";

export type Tone = "draft" | "posted" | "cancelled" | "neutral";
export type DocKind = "transfer" | "count" | "writeOff" | "opening";

const TONES: Record<DocKind, Record<string, Tone>> = {
  transfer: { draft: "draft", sent: "neutral", received: "posted", cancelled: "cancelled" },
  count: { in_progress: "draft", submitted: "neutral", posted: "posted", cancelled: "cancelled" },
  writeOff: { draft: "draft", posted: "posted", reversed: "cancelled", cancelled: "cancelled" },
  opening: { posted: "posted", undone: "cancelled" },
};
export const statusTone = (kind: DocKind, status: string): Tone => TONES[kind][status] ?? "neutral";

// the quantity rules a line editor needs live in stock-qty.ts (a line editor ships only them; nav N4a round 1)
export { QTY_DECIMALS, baseQtyIssue, qtyDecimalsFor, storedQty } from "./stock-qty";
import { storedQty } from "./stock-qty";

/**
 * m-k: the branches a transfer list is read for. The shell's branch when one is chosen; for a member limited to some branches, every
 * active branch he covers (not only the first); an all-branch member without a chosen branch is not filtered (RLS shows him all).
 */
export function outgoingBranches(current: string | null, allBranches: boolean, branches: { id: string; isActive: boolean }[]): string[] | undefined {
  if (current) return [current];
  if (allBranches) return undefined;
  return branches.filter((b) => b.isActive).map((b) => b.id);
}

/** opening_stock_* take 1..1000 rows (R28/R29). The action schema says the same (schemas.ts OPENING_MAX_ROWS; a unit test keeps them
 * equal): a copy, so zod stays out of the browser. */
export const OPENING_ROWS_CAP = 1000;
/** R47: quantities keep 3 decimals for every unit until the per-unit flag (O22, migration 12); a unit cost keeps 6. */
export const OPENING_QTY_DECIMALS = 3;
export const OPENING_COST_DECIMALS = 6;

/** Stock document lists read the latest STOCK_LIST_CAP documents; a list that comes back full says so on screen. */
export const STOCK_LIST_CAP = 100;
/** The opening-stock history reads fewer: one or two per company is normal. */
export const OPENING_HISTORY_CAP = 50;
export const listIsCapped = (count: number, cap: number = STOCK_LIST_CAP): boolean => count >= cap;

type QtyIssue = Exclude<QuantityProblem, null>;

// ---------------------------------------------------------------- transfer receipt
export type ReceiveProblem = "missing" | "exceeds" | "noteRequired" | QtyIssue;
export type ReceiveLine = { lineId: string; qtyReceived: string; note?: string };

/**
 * One final receipt (TRD 03 §5.4 m-5): EVERY line must carry the quantity actually received (0 allowed); a line received short needs a
 * note and is a shortage. Nothing is sent until every line is confirmed and valid.
 */
export function receivePlan(
  lines: { lineId: string; sent: string; decimals: number }[],
  entries: Record<string, { text: string; note: string } | undefined>,
): { ok: true; lines: ReceiveLine[]; short: string[]; problems: Record<string, never> } | { ok: false; problems: Record<string, ReceiveProblem>; short: string[] } {
  const problems: Record<string, ReceiveProblem> = {};
  const out: ReceiveLine[] = [];
  const short: string[] = [];
  for (const l of lines) {
    const e = entries[l.lineId];
    if (!e || e.text.trim() === "") { problems[l.lineId] = "missing"; continue; }
    const q = parseQuantity(e.text, { decimals: l.decimals });
    if (!q.ok) { problems[l.lineId] = q.problem; continue; }
    const cmp = compareDecimal(q.value, l.sent);
    if (cmp === 1) { problems[l.lineId] = "exceeds"; continue; }
    const note = e.note.trim();
    if (cmp === -1) {
      short.push(l.lineId);
      if (!note) { problems[l.lineId] = "noteRequired"; continue; }
    }
    out.push(note ? { lineId: l.lineId, qtyReceived: q.value, note } : { lineId: l.lineId, qtyReceived: q.value });
  }
  if (Object.keys(problems).length > 0) return { ok: false, problems, short };
  return { ok: true, lines: out, short, problems: {} };
}

// ---------------------------------------------------------------- who approves (hints; the RPC decides and its refusal is shown)
export type ApprovalPath = "self" | "approval";

/** Posting a write-off: the owner (O16) or an approver who is not a maker posts from his own session; anyone else needs a PIN. */
export function postPath(me: Me, doc: { makers: string[] }, canAdjust: boolean): ApprovalPath {
  if (me.role === "owner") return "self";
  return canAdjust && !doc.makers.includes(me.userId) ? "self" : "approval";
}

/** Reversing: anyone who took part in the original (maker, poster, approver; R37 m-2) needs another approver, except the owner. */
export function reversePath(me: Me, doc: { makers: string[]; postedBy: string | null; approvedBy: string | null }, canAdjust: boolean): ApprovalPath {
  if (me.role === "owner") return "self";
  const tookPart = doc.makers.includes(me.userId) || doc.postedBy === me.userId || doc.approvedBy === me.memberId;
  return canAdjust && !tookPart ? "self" : "approval";
}

/** A transfer shortage: the owner approves it himself (O16); anyone else needs a holder of inventory.adjust over the SOURCE branch. */
export const shortagePath = (me: Me): ApprovalPath => (me.role === "owner" ? "self" : "approval");

/** The context a write-off token is bound to: the version shown with the lines (post-v<n>), or the reversal. */
export function writeOffContext(id: string, what: { post: number } | "reverse") {
  return { type: "stock_write_off" as const, id, reason: what === "reverse" ? "reverse" : `post-v${what.post}` };
}
export const shortageContext = (id: string) => ({ type: "stock_transfer" as const, id, reason: "transfer_shortage" as const });

// ---------------------------------------------------------------- document lines (transfer, write-off)
export type LineDraft = {
  key: string; itemId: string; unitId: string; qty: string; batchId: string; trackBatches: boolean; decimals: number; note: string;
  /** write-off only: a line's own reason ("" = the document's) */
  reason: string;
};
export type LineProblem = "item" | "qty" | "batch" | "expiry" | QtyIssue;
export type LinePayload = { itemId: string; unitId: string; qty: string; batchId?: string; note?: string; reason?: string };

export function linePayloads(lines: LineDraft[]): { ok: true; lines: LinePayload[]; problems: Record<string, never> } | { ok: false; problems: Record<string, LineProblem> } {
  const problems: Record<string, LineProblem> = {};
  const out: LinePayload[] = [];
  for (const l of lines) {
    if (!l.itemId || !l.unitId) { problems[l.key] = "item"; continue; }
    if (l.qty.trim() === "") { problems[l.key] = "qty"; continue; }
    const q = parseQuantity(l.qty, { decimals: l.decimals });
    if (!q.ok) { problems[l.key] = q.problem; continue; }
    if (compareDecimal(q.value, "0") !== 1) { problems[l.key] = "qty"; continue; }
    if (l.trackBatches && !l.batchId) { problems[l.key] = "batch"; continue; }
    const p: LinePayload = { itemId: l.itemId, unitId: l.unitId, qty: q.value };
    if (l.batchId) p.batchId = l.batchId;
    if (l.note.trim()) p.note = l.note.trim();
    if (l.reason) p.reason = l.reason;
    out.push(p);
  }
  return Object.keys(problems).length ? { ok: false, problems } : { ok: true, lines: out, problems: {} };
}

// ---------------------------------------------------------------- count entry
export const countKey = (itemId: string, batchId: string | null) => `${itemId}:${batchId ?? ""}`;
export type CountEntry = { itemId: string; batchId: string | null; text: string; saved: string | null };
export type CountPayload = { itemId: string; batchId?: string; countedQty: string };
export const RECORD_CHUNK = 500;
/** Nothing is written in the field (a zero is a count, not a blank). */
export const isBlankCount = (text: string): boolean => { const q = parseQuantity(text); return q.ok && q.value === ""; };

/**
 * The entries to save: typed and valid, in chunks of at most 500 (stock_count_record's limit). Malformed ones are problems. A number typed again that equals the
 * saved one is sent too (T014): the item was counted again, and the line takes the new moment.
 */
export function countChunks(entries: Record<string, CountEntry>, decimalsOf: (itemId: string) => number): { chunks: CountPayload[][]; problems: Record<string, QtyIssue> } {
  const problems: Record<string, QtyIssue> = {};
  const all: CountPayload[] = [];
  for (const [key, e] of Object.entries(entries)) {
    if (isBlankCount(e.text)) continue;
    const q = parseQuantity(e.text, { decimals: decimalsOf(e.itemId) });
    if (!q.ok) { problems[key] = q.problem; continue; }
    all.push(e.batchId ? { itemId: e.itemId, batchId: e.batchId, countedQty: q.value } : { itemId: e.itemId, countedQty: q.value });
  }
  const chunks: CountPayload[][] = [];
  for (let i = 0; i < all.length; i += RECORD_CHUNK) chunks.push(all.slice(i, i + RECORD_CHUNK));
  return { chunks, problems };
}

/** One call of a count save, from its sending until the server's answer settles its lines. */
export type CountCall = { id: string; lines: CountPayload[] };

/**
 * The calls of a count save and their request ids: the same id for a repeat after a lost answer, a new one for anything else (T014): 98, 97, then 98 are three
 * saves, and the third is never taken for a repeat of the first.
 * A call without an answer may have been taken, so what the server holds of its lines is not known. It is kept until it is answered or a later number of the line is
 * taken, and goes again only as it was, under its id, never inside another call (`unanswered`):
 *  - with a line still as it was sent, or with two lines and more: before anything else of these lines, so that no line is counted twice or put back;
 *  - its only line has another number now: it does not go again, the new number replaces it;
 *  - its only line was cleared since: the last one goes again, for a recorded count cannot be cleared and its number has to be known.
 */
export function countRequestIds(newId: () => string) {
  // `same`: the lines not typed again since it was sent; `blank`: those cleared since; `open`: those of which no later number was taken
  type Kept = CountCall & { sig: string; same: Set<string>; blank: Set<string>; open: Set<string> };
  let calls: Kept[] = [];
  const keyOf = (c: CountPayload) => countKey(c.itemId, c.batchId ?? null);
  const live = (sig: string) => calls.find((c) => c.sig === sig && c.same.size === c.lines.length);
  function call(chunk: CountPayload[]): CountCall {
    const sig = JSON.stringify(chunk);
    const known = live(sig);
    if (known) return known;
    const keys = chunk.map(keyOf);
    const made: Kept = { id: newId(), lines: chunk, sig, same: new Set(keys), blank: new Set(), open: new Set(keys) };
    calls.push(made);
    return made;
  }
  return {
    call,
    of: (chunk: CountPayload[]): string => call(chunk).id,
    /** The calls to send again before anything else; with a `key`, those that carry this line. */
    unanswered: (key?: string): CountCall[] => calls.filter((c, i) => (key === undefined || c.lines.some((l) => keyOf(l) === key))
      && (c.lines.length > 1 || c.same.size > 0 || [...c.blank].some((k) => !calls.slice(i + 1).some((later) => later.open.has(k))))),
    /** What the server holds of the line is not known: a call that carries it has no answer. */
    holds: (key: string): boolean => calls.some((c) => c.open.has(key)),
    /** The call was taken: its numbers replace those of earlier calls. Returns its lines not typed again since it was sent. */
    answered(chunk: CountPayload[], id = live(JSON.stringify(chunk))?.id): string[] {
      const done = calls.find((c) => c.id === id);
      for (const k of chunk.map(keyOf)) for (const c of calls) c.open.delete(k);
      calls = calls.filter((c) => c !== done && c.open.size > 0);
      return [...(done?.same ?? [])];
    },
    /** The call was refused, and nothing of it was or will be written. */
    ended(id: string) { calls = calls.filter((c) => c.id !== id); },
    typed(key: string, blank = false) {
      for (const c of calls) {
        if (!c.open.has(key)) continue;
        c.same.delete(key);
        if (blank) c.blank.add(key); else c.blank.delete(key);
      }
    },
  };
}

/** The lines whose recorded count is not the one the person confirmed (null = not counted). */
export function changedCounts(confirmed: Record<string, string | null>, now: Record<string, string | null>): string[] {
  const same = (a: string | null, b: string | null) => (a === null || b === null ? a === b : compareDecimal(a, b) === 0);
  return [...new Set([...Object.keys(confirmed), ...Object.keys(now)])].filter((k) => !same(confirmed[k] ?? null, now[k] ?? null));
}

export const countProgress = (lines: { countedQty: string | null }[]) => ({ counted: lines.filter((l) => l.countedQty !== null).length, total: lines.length });

// ---------------------------------------------------------------- opening stock
export type OpeningDraft = { key: string; warehouseCode: string; itemCode: string; unit: string; qty: string; unitCost: string; batchNo: string; expiryDate: string };

export function openingRowsPayload(rows: OpeningDraft[]) {
  return rows.map((r) => {
    const out: { warehouse_code: string; item_code: string; unit: string; qty: string; unit_cost: string; batch_no?: string; expiry_date?: string } = {
      warehouse_code: r.warehouseCode.trim(), item_code: r.itemCode.trim(), unit: r.unit.trim(), qty: plainOr(r.qty), unit_cost: plainOr(r.unitCost),
    };
    if (r.batchNo.trim()) out.batch_no = r.batchNo.trim();
    if (r.expiryDate) out.expiry_date = r.expiryDate;
    return out;
  });
}
const plainOr = (text: string) => { const q = parseQuantity(text); return q.ok ? q.value : text.trim(); };

/** Problems the screen finds before asking the server, keyed "<row>.<field>" with the RPC's field names (row from 1). */
export function openingClientErrors(rows: OpeningDraft[]): Record<string, string> {
  const out: Record<string, string> = {};
  rows.forEach((r, i) => {
    const n = i + 1;
    if (!r.warehouseCode.trim()) out[`${n}.warehouse`] = "required";
    if (!r.itemCode.trim()) out[`${n}.item`] = "required";
    if (!r.unit.trim()) out[`${n}.unit`] = "required";
    const q = parseQuantity(r.qty, { decimals: OPENING_QTY_DECIMALS });
    if (r.qty.trim() === "") out[`${n}.qty`] = "required";
    else if (!q.ok) out[`${n}.qty`] = q.problem;
    else if (compareDecimal(q.value, "0") !== 1) out[`${n}.qty`] = "invalid";
    const c = parseQuantity(r.unitCost, { decimals: OPENING_COST_DECIMALS });
    if (r.unitCost.trim() === "") out[`${n}.unit_cost`] = "required";
    else if (!c.ok) out[`${n}.unit_cost`] = c.problem;
  });
  return out;
}

// ---------------------------------------------------------------- unsaved edits (I-1)

/** The head fields of a write-off draft that its signature compares (the server trims the note; docSignature trims strings). */
export const writeOffHead = (x: { warehouseId: string; reason: string; note: string; docDate?: string }, today = "") =>
  ({ w: x.warehouseId, reason: x.reason, note: x.note, date: docDateSignature(x.docDate ?? "", today) });

/**
 * The head fields of a transfer draft as the server stores them (I4-1): `staged` is kept only between warehouses of one branch;
 * between branches auto_receive is always false, so the draft reads back staged. `branchOf` gives a warehouse's branch.
 */
export function transferHead(x: { sourceWarehouseId: string; destWarehouseId: string; staged: boolean; note: string; docDate?: string }, branchOf: (warehouseId: string) => string | undefined, today = "") {
  const src = branchOf(x.sourceWarehouseId);
  const same = !!src && src === branchOf(x.destWarehouseId);
  return { src: x.sourceWarehouseId, dst: x.destWarehouseId, staged: same ? x.staged : true, note: x.note, date: docDateSignature(x.docDate ?? "", today) };
}

/**
 * What a draft holds, as text: equal for the same content however it was typed (digits read by R41a, notes trimmed, line keys and
 * display-only fields ignored). The editor compares it with the saved draft's; while they differ the draft has unsaved edits and
 * nothing may act on the stored version. An unreadable quantity is kept as typed, so it never equals a saved figure.
 */
export function docSignature(head: Record<string, string | boolean | null | undefined>, lines: LineDraft[]): string {
  const norm = storedQty;
  const h = Object.keys(head).sort().map((k) => [k, typeof head[k] === "string" ? (head[k] as string).trim() : head[k] ?? null]);
  // a line reason equal to the document's is «same as the document» (the saved draft reads it back as ""), m-f
  const docReason = typeof head.reason === "string" ? head.reason : "";
  return JSON.stringify([h, lines.map((l) => [l.itemId, l.unitId, norm(l.qty), l.batchId || "", l.note.trim(), l.reason && l.reason !== docReason ? l.reason : ""])]);
}

// ---------------------------------------------------------------- approval refusals (I-7)
export type Refusal = "wrongPin" | "locked" | "notAllowed" | "approverBranch" | "expired";
/**
 * The sentence for a refused approval. At the PIN step the server says only INVALID_APPROVER (a wrong PIN, or an approver who has not
 * set one or may not approve: not told apart, on purpose), with locked_until after too many tries. After a token: APPROVAL_REQUIRED means
 * this approver may not approve THIS document (took part in it); approver_branch that he does not cover the branch; a bare
 * INVALID_APPROVER that the approval expired (two minutes) or was used.
 */
export function approvalRefusal(res: { ok: boolean; code?: string; detail?: unknown }, stage: "pin" | "token"): Refusal | null {
  if (res.ok) return null;
  const d = (res.detail ?? {}) as { locked_until?: string; reason?: string };
  if (stage === "pin") return res.code === "INVALID_APPROVER" ? (d.locked_until ? "locked" : "wrongPin") : null;
  if (res.code === "APPROVAL_REQUIRED") return "notAllowed";
  if (res.code === "INVALID_APPROVER") return d.reason === "approver_branch" ? "approverBranch" : "expired";
  return null;
}

/**
 * After a count save: the typed entries still to keep. An entry goes only if what was sent for it is still what is on
 * screen, so a line typed, scanned or edited while the save was in flight stays, still unsaved (N-2).
 */
export function keepUnsent(current: Record<string, string>, sent: Record<string, string>): Record<string, string> {
  return Object.fromEntries(Object.entries(current).filter(([k, v]) => sent[k] !== v));
}

/** The sentence after a count step: a retried step that had already happened says so (it never claims "no balance changed"), m-j. */
export function countStepMessage(kind: "submit" | "post" | "cancel", data: { alreadyDone?: boolean; adjusted?: number } | undefined):
  { key: string; values?: Record<string, number> } {
  if (data?.alreadyDone) return { key: `alreadyDone.${kind}` };
  if (kind === "post") return { key: "posted", values: { adjusted: data?.adjusted ?? 0 } };
  return { key: kind === "submit" ? "submitted" : "cancelled" };
}
