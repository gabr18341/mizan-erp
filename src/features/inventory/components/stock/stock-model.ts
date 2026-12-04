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

/** Decimal places a quantity may have: weighed items 3 (kg to the gram); every other item is capped at 3 too for now (ruling R47). */
/** The decimals of a quantity in a unit the page does not know (the server decides, O22). */
export const QTY_DECIMALS = 3;
/**
 * O22: the decimals a quantity box takes in a unit — 0 when the unit does not allow fractions (a piece, a carton), 3 when it does
 * (kilo, litre); a weighed item takes 3 in its base unit whatever the flag. `fractions` maps unit id -> allows_fractions; a unit that is
 * not in it keeps QTY_DECIMALS (the server's fraction_not_allowed is the rule).
 */
export function qtyDecimalsFor(item: { isWeighed: boolean; baseUnitId: string | null }, unitId: string, fractions: Record<string, boolean>): number {
  if (item.isWeighed && item.baseUnitId === unitId) return 3;
  if (!(unitId in fractions)) return QTY_DECIMALS;
  return fractions[unitId] ? 3 : 0;
}

/**
 * R54, the client mirror of the server's fraction_base_qty (private.qty_fraction_check stays the rule): on a base unit that does not allow
 * fractions, a quantity entered in another unit must be whole once converted (qty x factor; a weighed item: at most 3 decimals). Null when
 * fine or when the page does not know enough (no factor, the base unit's flag unknown, text that is not a number yet).
 */
export function baseQtyIssue(item: { isWeighed: boolean; baseUnitId: string | null }, unitId: string, factor: string | undefined, qty: string,
  fractions: Record<string, boolean>): { baseQty: string } | null {
  if (!item.baseUnitId || unitId === item.baseUnitId || factor === undefined || fractions[item.baseUnitId] !== false) return null;
  if (!/^\d+(\.\d+)?$/.test(qty) || !/^\d+(\.\d+)?$/.test(factor)) return null;
  const b = mulDec(qty, factor);
  const [, frac = ""] = b.split(".");
  const ok = frac.length === 0 || (item.isWeighed && frac.length <= 3);
  return ok ? null : { baseQty: b };
}

/** exact product of two plain decimals as a plain decimal (no binary rounding: 0.3 x 24 = 7.2), trailing zeros dropped */
function mulDec(a: string, b: string): string {
  const [ai, af = ""] = a.split(".");
  const [bi, bf = ""] = b.split(".");
  const p = (BigInt(ai + af) * BigInt(bi + bf)).toString();
  const scale = af.length + bf.length;
  const padded = p.padStart(scale + 1, "0");
  const int = padded.slice(0, padded.length - scale) || "0";
  const frac = padded.slice(padded.length - scale).replace(/0+$/, "");
  return frac ? `${BigInt(int).toString()}.${frac}` : BigInt(int).toString();
}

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

/** The entries to save: changed and valid, in chunks of at most 500 (stock_count_record's limit). Malformed ones are problems. */
export function countChunks(entries: Record<string, CountEntry>, decimalsOf: (itemId: string) => number): { chunks: CountPayload[][]; problems: Record<string, QtyIssue> } {
  const problems: Record<string, QtyIssue> = {};
  const all: CountPayload[] = [];
  for (const [key, e] of Object.entries(entries)) {
    if (e.text.trim() === "") continue;
    const q = parseQuantity(e.text, { decimals: decimalsOf(e.itemId) });
    if (!q.ok) { problems[key] = q.problem; continue; }
    if (e.saved !== null && compareDecimal(q.value, e.saved) === 0) continue;
    all.push(e.batchId ? { itemId: e.itemId, batchId: e.batchId, countedQty: q.value } : { itemId: e.itemId, countedQty: q.value });
  }
  const chunks: CountPayload[][] = [];
  for (let i = 0; i < all.length; i += RECORD_CHUNK) chunks.push(all.slice(i, i + RECORD_CHUNK));
  return { chunks, problems };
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
/**
 * A typed quantity as the server stores it and reads it back (I4-1): the parsed plain decimal (R41a), then numeric's text without
 * leading zeros ("06" -> "6", "00.5" -> "0.5") and plain() without trailing zeros ("6.500" -> "6.5"). An unreadable one is kept
 * apart ("?" + as typed), so it never equals a saved figure.
 */
export function storedQty(v: string): string {
  const q = parseQuantity(v);
  if (!q.ok) return `?${v}`;
  return q.value.replace(/^0+(?=\d)/, "").replace(/(\.\d*?)0+$/, "$1").replace(/\.$/, "");
}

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
