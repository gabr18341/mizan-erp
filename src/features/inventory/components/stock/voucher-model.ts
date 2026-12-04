// Pure rules of the manual stock voucher screens (side task SV): what the SCREEN does (the cost column, the payload, the unsaved-edit
// signature, where each server error is shown). Every rule of the voucher itself (reasons, accounts, cost, stock, branch scope) is the RPCs'.
import { compareDecimal } from "@/lib/money/decimal-sum";
import { parseQuantity } from "@/lib/money/numerals";
import type { ActionResult } from "@/lib/actions/result";
import type { VoucherDirection } from "@/types/voucher";
import type { LineProblem } from "./stock-model";
import { docDateSignature, isLineDateError, lineDateValues } from "./doc-date";
import { storedQty } from "./stock-model";

/** the route segment of a direction (under /inventory) */
export const voucherPath = (direction: VoucherDirection): string => (direction === "issue" ? "issue-vouchers" : "receipt-vouchers");

export const COST_DECIMALS = 6;
/** The words of the cost column (messages `inventoryCost.vouchers`, server-only: read for a cost holder and passed down as props). */
export type VoucherCostLabels = { unitCost: string; average: string; unknown: string };

/** The unit-cost column exists for a receipt AND a member who holds inventory.cost.view; otherwise it is never rendered, read or sent (O27). */
export const costColumnShown = (direction: VoucherDirection, costVisible: boolean): boolean => direction === "receipt" && costVisible;

/** The fields of a voucher line the voucher editor adds to the document line (all optional: an issue uses batchId only). */
export type VoucherLineExtras = {
  batchNo?: string; expiryDate?: string;
  /** the cost as typed or prefilled, per ENTERED unit */
  unitCost?: string;
  /** true once a person typed the cost, or it came from the stored draft as an explicit cost; an untouched prefill is never sent */
  costTouched?: boolean;
  /** the item's average per BASE unit: undefined = not read (yet), null = no known cost */
  avgBase?: string | null;
};
export type VoucherLineDraft = {
  key: string; itemId: string; unitId: string; qty: string; batchId: string; trackBatches: boolean; decimals: number; note: string;
} & VoucherLineExtras;

/** a × b for non-negative plain decimals, rounded half up to `scale` decimals, trailing zeros dropped ("" when either is not a plain decimal) */
export function mulRound(a: string, b: string, scale = COST_DECIMALS): string {
  if (!/^\d+(\.\d+)?$/.test(a) || !/^\d+(\.\d+)?$/.test(b)) return "";
  const [ai, af = ""] = a.split(".");
  const [bi, bf = ""] = b.split(".");
  const p = BigInt(ai + af) * BigInt(bi + bf);
  const s = af.length + bf.length;
  const TEN = BigInt(10);
  const n = s <= scale ? p * TEN ** BigInt(scale - s) : (p + TEN ** BigInt(s - scale) / BigInt(2)) / TEN ** BigInt(s - scale);
  const t = n.toString().padStart(scale + 1, "0");
  const frac = t.slice(-scale).replace(/0+$/, "");
  return frac ? `${t.slice(0, -scale)}.${frac}` : t.slice(0, -scale);
}

/** The cost a line starts from: the average per base unit times the unit's factor ("" when no average is known). */
export const entryCost = (avgBase: string | null | undefined, factor: string | undefined): string => (avgBase && factor ? mulRound(avgBase, factor) : "");

export type VoucherProblem = LineProblem;
export type VoucherLinePayload = { itemId: string; unitId: string; qty: string; note?: string; batchId?: string; batchNo?: string; expiryDate?: string; unitCost?: string };

/**
 * What to send for the lines. An issue sends the batch it names (none = the oldest expiry first at posting). A receipt of a batch-tracked
 * item needs a batch number and an expiry date. The unit cost is sent ONLY when the member holds the cost permission, the line is a
 * receipt, and the cost was typed or came from the stored draft (an untouched prefill is the average, which the server reads itself at
 * posting): a member without the permission never produces a cost key.
 */
export function voucherLinePayloads(lines: VoucherLineDraft[], o: { direction: VoucherDirection; costVisible: boolean }):
  { ok: true; lines: VoucherLinePayload[] } | { ok: false; problems: Record<string, VoucherProblem> } {
  const problems: Record<string, VoucherProblem> = {};
  const out: VoucherLinePayload[] = [];
  for (const l of lines) {
    if (!l.itemId || !l.unitId) { problems[l.key] = "item"; continue; }
    if (l.qty.trim() === "") { problems[l.key] = "qty"; continue; }
    const q = parseQuantity(l.qty, { decimals: l.decimals });
    if (!q.ok) { problems[l.key] = q.problem; continue; }
    if (compareDecimal(q.value, "0") !== 1) { problems[l.key] = "qty"; continue; }
    const p: VoucherLinePayload = { itemId: l.itemId, unitId: l.unitId, qty: q.value };
    if (l.note.trim()) p.note = l.note.trim();
    if (o.direction === "issue") {
      if (l.batchId) p.batchId = l.batchId;
    } else {
      if (l.trackBatches) {
        if (!(l.batchNo ?? "").trim()) { problems[l.key] = "batch"; continue; }
        if (!l.expiryDate) { problems[l.key] = "expiry"; continue; }
        p.batchNo = (l.batchNo ?? "").trim();
        p.expiryDate = l.expiryDate;
      }
      if (costColumnShown(o.direction, o.costVisible) && l.costTouched && (l.unitCost ?? "").trim() !== "") {
        const c = parseQuantity(l.unitCost ?? "", { decimals: COST_DECIMALS });
        if (!c.ok) { problems[l.key] = c.problem; continue; }
        p.unitCost = c.value;
      }
    }
    out.push(p);
  }
  return Object.keys(problems).length ? { ok: false, problems } : { ok: true, lines: out };
}

/**
 * What a draft holds, as text (like docSignature): equal for the same content however it was typed. The cost counts only when it is part
 * of what would be sent (touched), so an untouched prefill never makes a draft «changed».
 */
export function voucherSignature(head: { warehouseId: string; reasonId: string; note: string; docDate?: string }, lines: VoucherLineDraft[], o: { direction: VoucherDirection; costVisible: boolean; today?: string }): string {
  const showCost = costColumnShown(o.direction, o.costVisible);
  return JSON.stringify([
    [head.warehouseId, head.reasonId, head.note.trim(), docDateSignature(head.docDate ?? "", o.today ?? "")],
    lines.map((l) => [
      l.itemId, l.unitId, storedQty(l.qty), o.direction === "issue" ? l.batchId || "" : (l.batchNo ?? "").trim(), o.direction === "receipt" ? l.expiryDate ?? "" : "", l.note.trim(),
      showCost && l.costTouched && (l.unitCost ?? "").trim() !== "" ? storedQty(l.unitCost ?? "") : "",
    ]),
  ]);
}

// ---------------------------------------------------------------- where each server error is shown
export type Msg = { key: string; values?: Record<string, string | number> };
export type VoucherErrorPlan = {
  /** the banner (null = nothing beyond the marked fields and lines) */
  form: Msg | null; fields: Record<string, Msg | Msg[]>; lines: Record<number, Msg[]>;
  /** DOCUMENT_NOT_DRAFT: nothing to scold, the page is read again */
  quiet?: "notDraft";
};
export type PlanCtx = {
  /** whether the member holds inventory.cost.view (changes who can fix a missing cost) */
  costVisible: boolean;
  /** item id -> its name, for the sentences that name a line's item */
  itemNames: Record<string, string>;
  /** the editor's lines in order (1-based position = the server's `line`) */
  lines: { itemId: string; batchId: string }[];
  /** the company's day from the server (the day a count refusal suggests is never after it) */
  today?: string;
  /** dd/mm/yyyy from an ISO day */
  day: (iso: string) => string;
};

/** the (field.code) pairs that have their own sentence under errors.voucher.header / errors.voucher.line (both languages are tested) */
export const HEADER_ERRORS: Record<string, readonly string[]> = {
  warehouse_id: ["required", "invalid", "not_found", "transit", "inactive"],
  reason_id: ["required", "invalid", "not_found", "wrong_direction", "inactive", "account_not_mapped", "account_invalid"],
  note: ["invalid"], lines: ["invalid", "too_many_lines"], request_id: ["conflict"],
  // the document date (O32): a future or impossible day, a day before the first fiscal year, and (per line, at posting) a day on or before a
  // posted count of the item or before its opening balance; before_send / before_original belong to transfers and reversals
  doc_date: ["future", "invalid", "no_fiscal_period", "before_count", "before_opening"],
};
export const LINE_ERRORS: Record<string, readonly string[]> = {
  item_id: ["required", "invalid", "not_found", "not_stock"], unit_id: ["invalid", "not_found"], qty: ["invalid"],
  batch_id: ["invalid", "not_tracked", "not_found", "not_allowed"], batch_no: ["BATCH_REQUIRED", "invalid", "not_tracked", "not_allowed"],
  expiry_date: ["required", "invalid", "not_tracked", "conflict", "not_allowed"], unit_cost: ["invalid", "not_allowed", "cost_required", "cost_required_nocost"],
  note: ["invalid"], line: ["invalid"],
};
/** the message key of a line error; the cost field's sentences live under `cost` (the raw field name never appears in a page that is not about cost) */
const lineKey = (field: string, code: string): string => `voucher.line.${field === "unit_cost" ? "cost" : field}.${code}`;
/** every key the plan can produce under the `errors` namespace besides the code sentences (a test holds them against ar.json and en.json) */
export const VOUCHER_MESSAGE_KEYS: string[] = [
  "voucher.noPost", "voucher.costEdit", "voucher.periodClosed", "voucher.insufficientStock", "voucher.insufficientStockItem", "voucher.expiredBatch", "voucher.expiredBatchForm",
  "voucher.requestConflict", "voucher.fixLines", "voucher.internal",
  ...Object.entries(HEADER_ERRORS).flatMap(([f, cs]) => cs.map((c) => `voucher.header.${f}.${c}`)),
  ...Object.entries(LINE_ERRORS).flatMap(([f, cs]) => cs.map((c) => lineKey(f, c))),
];

type Err = { field?: string; code?: string; line?: number } & Record<string, unknown>;
const text = (v: unknown): string => (v === null || v === undefined ? "" : String(v).includes(".") ? String(v).replace(/0+$/, "").replace(/\.$/, "") : String(v));
const extra = (e: Record<string, unknown>) => Object.fromEntries(Object.entries(e).filter(([k, v]) => k !== "field" && k !== "code" && (typeof v === "string" || typeof v === "number"))) as Record<string, string | number>;

/**
 * The plan for a failed result: a banner, a message per header field, and messages per line (1-based position). Any error the plan
 * does not know becomes a generic sentence (errors.UNKNOWN / errors.field.invalid): a raw code or message is never shown.
 */
export function voucherErrorPlan(res: ActionResult<unknown> | undefined, ctx: PlanCtx): VoucherErrorPlan {
  const plan: VoucherErrorPlan = { form: null, fields: {}, lines: {} };
  if (!res) return { ...plan, form: { key: "network" } };
  if (res.ok) return plan;
  const detail = (res.detail ?? {}) as { errors?: Err[]; permission?: string; code?: string; field?: string } & Record<string, unknown>;
  const addLine = (n: number, m: Msg) => { (plan.lines[n] ??= []).push(m); };
  const itemName = (id: unknown) => ctx.itemNames[String(id)] ?? "";
  /** lines of an item (and of a batch when the error names one) */
  const linesOf = (item: unknown, batch?: unknown): number[] => {
    const byItem = ctx.lines.map((l, i) => [l, i + 1] as const).filter(([l]) => l.itemId === item);
    const byBatch = batch ? byItem.filter(([l]) => l.batchId === batch) : [];
    return (byBatch.length ? byBatch : byItem).map(([, n]) => n);
  };

  switch (res.code) {
    case "DOCUMENT_NOT_DRAFT": return { ...plan, quiet: "notDraft" };
    case "INSUFFICIENT_PERMISSION":
      if (detail.code === "cost_restricted") return { ...plan, form: { key: "costRestricted" } };
      if (detail.permission === "inventory.voucher.post") return { ...plan, form: { key: "voucher.noPost" } };
      if (detail.permission === "inventory.cost.view") return { ...plan, form: { key: "voucher.costEdit" } };
      return { ...plan, form: { key: "INSUFFICIENT_PERMISSION" } };
    case "PERIOD_CLOSED": {
      // the period of the DOCUMENT's date is closed (O32): the sentence names that day and sits on the date field (the post dialog lists
      // it too); an answer without a date keeps the plain banner
      if (typeof detail.date !== "string") return { ...plan, form: { key: "PERIOD_CLOSED" } };
      return { ...plan, fields: { doc_date: { key: "voucher.periodClosed", values: { date: ctx.day(detail.date) } } } };
    }
    case "INSUFFICIENT_STOCK": {
      const values = { available: text(detail.available), requested: text(detail.requested) };
      const at = linesOf(detail.item_id, detail.batch_id);
      if (at.length === 0) return { ...plan, form: { key: "voucher.insufficientStockItem", values: { ...values, item: itemName(detail.item_id) } } };
      at.forEach((n) => addLine(n, { key: "voucher.insufficientStock", values }));
      return { ...plan, form: { key: "voucher.fixLines" } };
    }
    case "EXPIRED_BATCH": {
      const values = { date: typeof detail.expiry_date === "string" ? ctx.day(detail.expiry_date) : "" };
      const at = detail.batch_id ? ctx.lines.map((l, i) => [l, i + 1] as const).filter(([l]) => l.batchId === detail.batch_id).map(([, n]) => n) : [];
      if (at.length === 0) return { ...plan, form: { key: "voucher.expiredBatchForm", values } };
      at.forEach((n) => addLine(n, { key: "voucher.expiredBatch", values }));
      return { ...plan, form: { key: "voucher.fixLines" } };
    }
    case "DUPLICATE":
      return { ...plan, form: { key: detail.field === "request_id" ? "voucher.requestConflict" : "DUPLICATE" } };
    case "VALIDATION_FAILED": break;
    default:
      return { ...plan, form: { key: ERROR_CODE_KEYS.has(res.code) ? res.code : "UNKNOWN" } };
  }

  let unplaced: Msg | null = null;
  let anyLine = false;
  const dateLines: Msg[] = [];
  for (const e of detail.errors ?? []) {
    const field = String(e.field ?? "");
    const code = String(e.code ?? "");
    // a refusal of the DATE (a posted count or the opening balance is later), raised per line: said on the date, naming the item
    if (isLineDateError(field, code)) {
      const item = e.line !== undefined ? itemName(ctx.lines[e.line - 1]?.itemId) : "";
      dateLines.push({ key: `voucher.header.doc_date.${code}`, values: lineDateValues(e, item, { today: ctx.today }) });
      continue;
    }
    if (e.line !== undefined) {
      anyLine = true;
      if (field === "qty" && (code === "fraction_not_allowed" || code === "fraction_base_qty")) { addLine(e.line, { key: `field.${code}`, values: extra(e) }); continue; }
      if (field === "unit_cost" && code === "cost_required") {
        addLine(e.line, { key: lineKey("unit_cost", ctx.costVisible ? "cost_required" : "cost_required_nocost"), values: { item: itemName(e.item_id) } });
        continue;
      }
      addLine(e.line, LINE_ERRORS[field]?.includes(code) ? { key: lineKey(field, code) } : { key: "field.invalid" });
      continue;
    }
    if (field === "request_id" && code === "conflict") { plan.form = { key: "voucher.requestConflict" }; continue; }
    if (HEADER_ERRORS[field]?.includes(code)) {
      const m: Msg = { key: `voucher.header.${field}.${code}`, values: extra(e) };
      if (field === "warehouse_id" || field === "reason_id" || field === "note" || field === "doc_date") plan.fields[field] = m; else unplaced ??= m;
      continue;
    }
    unplaced ??= { key: "voucher.internal" };
  }
  if (dateLines.length > 0) plan.fields.doc_date = dateLines.length === 1 && !plan.fields.doc_date ? dateLines[0] : [...(plan.fields.doc_date ? [plan.fields.doc_date as Msg] : []), ...dateLines];
  if (!plan.form) plan.form = unplaced ?? { key: anyLine || Object.keys(plan.fields).length ? "VALIDATION_FAILED" : "voucher.internal" };
  return plan;
}

const ERROR_CODE_KEYS = new Set([
  "NOT_AUTHENTICATED", "NOT_A_MEMBER", "BRANCH_OUT_OF_SCOPE", "SUBSCRIPTION_READ_ONLY", "NOT_FOUND", "PERIOD_CLOSED", "UNBALANCED_ENTRY", "RATE_LIMITED", "IN_USE", "UNKNOWN",
]);

/** A plan as the messages the screen shows (`say` = the translator of the `errors` namespace); shared by the client hook and the design previews. */
export type VoucherErrorsView = { form: string | null; fields: Record<string, string>; lines: Record<number, string>; rows: Record<number, Record<string, string>>; quiet?: "notDraft";
  /** the banner only says «check the marked fields» (never shown above a specific sentence) */ genericForm?: boolean };
export function planMessages(plan: VoucherErrorPlan, say: (m: Msg) => string): VoucherErrorsView {
  return {
    form: plan.form ? say(plan.form) : null,
    // several refusals of the date (one per refused line) are said together
    fields: Object.fromEntries(Object.entries(plan.fields).map(([k, m]) => [k, Array.isArray(m) ? m.map(say).join(" · ") : say(m)])),
    lines: Object.fromEntries(Object.entries(plan.lines).map(([n, ms]) => [Number(n), ms.map(say).join(" · ")])),
    rows: {},
    ...(plan.form && GENERIC_BANNERS.has(plan.form.key) ? { genericForm: true } : {}),
    ...(plan.quiet ? { quiet: plan.quiet } : {}),
  };
}

/** the banners that only say «check the marked fields»: not shown above a specific sentence */
export const GENERIC_BANNERS = new Set(["VALIDATION_FAILED", "voucher.fixLines"]);

/**
 * What the post dialog lists under its banner: the header refusals (warehouse, reason, note: the editor marks them too when it is open)
 * and then one «line n: …» sentence per refused line. A refusal that names only a header field is never left as the generic banner alone.
 */
export function dialogRefusals(view: Pick<VoucherErrorsView, "fields" | "lines">, lineLabel: (n: number) => string): string[] {
  return [
    ...Object.values(view.fields),
    ...Object.entries(view.lines).map(([n, text]) => `${lineLabel(Number(n))}: ${text}`),
  ];
}
