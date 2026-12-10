// A customer's opening balance (nav round N4 item 1; customer_opening_set / customer_opening_undo, migration 20270113000005), pure: the
// lines the form keeps, the payload the action sends and every refusal of the two RPCs as the customer page says it.
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { parseAmountInput } from "@/lib/money/parse";
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";

export type OpeningLine = { amount: string; dueDate: string; reference: string };
export const EMPTY_OPENING_LINE: OpeningLine = { amount: "", dueDate: "", reference: "" };
export const MAX_OPENING_LINES = 200;

/** The lines a user filled in (an empty row is ignored), as the action takes them. */
export function openingLines(lines: OpeningLine[]): { amount: string; dueDate?: string; reference?: string }[] {
  return lines.filter((l) => l.amount.trim() !== "" || l.dueDate !== "" || l.reference.trim() !== "")
    .map((l) => ({ amount: parseAmountInput(l.amount) ?? l.amount.trim(), ...(l.dueDate ? { dueDate: l.dueDate } : {}), ...(l.reference.trim() ? { reference: l.reference.trim() } : {}) }));
}

/** The exact sum of the lines that parse (what the opening will put on the customer), as decimal text; null when none parses. */
export function openingTotal(lines: OpeningLine[]): string | null {
  const xs = lines.map((l) => parseAmountInput(l.amount)).map((v) => (v === null ? null : parseUnits(v, 4))).filter((v): v is bigint => v !== null);
  return xs.length === 0 ? null : unitsToFixed(xs.reduce((a, b) => a + b, BigInt(0)), 4);
}

export type OpeningErrors = { form: string | null; lines: Record<number, Partial<Record<"amount" | "dueDate" | "reference", string>>>; reason?: string;
  /** the server's refusal the form sentence says: its fix action travels with it (nav N3) */
  refusal?: ActionResult<unknown> | null };

/**
 * `to` = the "sales.customers.opening.errors" translator, `te` = "errors". A line's error {line, field, code} goes under its line (1-based,
 * the payload's order); a negative amount (O40) is the plain explanation of why an advance is not entered here. Header refusals have their
 * own sentence (`<field>.<code>`), anything else the shared one (PERIOD_CLOSED, INSUFFICIENT_PERMISSION, exchange_rate/missing…).
 */
export function openingErrorsOf(to: ErrorsTranslator, te: ErrorsTranslator, res: ActionResult<unknown> | undefined): OpeningErrors {
  const out: OpeningErrors = { form: null, lines: {}, refusal: res && !res.ok ? res : null };
  if (!res || res.ok) return out;
  const d = (res.detail ?? {}) as { errors?: ({ field: string; code: string; line?: number; reason?: string } & Record<string, unknown>)[]; field?: string; permission?: string };
  const header: string[] = [];
  for (const e of d.errors ?? []) {
    // a line of the RPC ({line}) or of the action's own check (lines.<i>.<field>, 0-based)
    const m = /^lines\.(\d+)\.(amount|dueDate|reference)$/.exec(e.field);
    const line = e.line ?? (m ? Number(m[1]) + 1 : undefined);
    const field = m ? m[2] : e.field === "due_date" ? "dueDate" : e.field;
    if (line !== undefined && (field === "amount" || field === "dueDate" || field === "reference")) {
      const text = to.has(`line.${field}.${e.code}`) ? to(`line.${field}.${e.code}`) : fieldMessage(te, field, e.code);
      (out.lines[line] ??= {})[field] ??= text;
      continue;
    }
    if (e.field === "reason") { out.reason = to("reasonRequired"); continue; }
    if (to.has(`${e.field}.${e.code}`)) header.push(to(`${e.field}.${e.code}`, e.code === "too_many" ? { max: Number(e.max ?? MAX_OPENING_LINES) } : {}));
    else if (e.field === "opening_id" && e.code === "not_reversible") header.push(to("opening_id.not_reversible"));
    else if (line !== undefined) (out.lines[line] ??= {}).amount ??= fieldMessage(te, e.field, e.code);
    else header.push(errorMessage(te, { ok: false, code: res.code, detail: { errors: [e] } }) ?? te("VALIDATION_FAILED"));
  }
  if (header.length > 0) out.form = [...new Set(header)].join(" · ");
  else if (res.code === "DUPLICATE") out.form = to("duplicate");
  else if (res.code === "INSUFFICIENT_PERMISSION") out.form = to(d.permission === "owner" ? "ownerOnly" : "noPermission");
  else if (res.code === "DOCUMENT_NOT_DRAFT") out.form = to("alreadyUndone");
  else if (res.code === "NOT_FOUND") out.form = to("notFound");
  else if (res.code !== "VALIDATION_FAILED" || (Object.keys(out.lines).length === 0 && !out.reason)) out.form = errorMessage(te, res);
  return out;
}
