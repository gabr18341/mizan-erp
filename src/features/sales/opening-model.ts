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

const filled = (l: OpeningLine) => l.amount.trim() !== "" || l.dueDate !== "" || l.reference.trim() !== "";

/** The lines a user filled in (an empty row is ignored), as the action takes them. */
export function openingLines(lines: OpeningLine[]): { amount: string; dueDate?: string; reference?: string }[] {
  return lines.filter(filled)
    .map((l) => ({ amount: parseAmountInput(l.amount) ?? l.amount.trim(), ...(l.dueDate ? { dueDate: l.dueDate } : {}), ...(l.reference.trim() ? { reference: l.reference.trim() } : {}) }));
}

/**
 * Review M2: the screen row (0-based) of each SENT line, so the server's {line: n} (1-based, the sent order) is shown under the row it is
 * about even with blank rows between filled ones.
 */
export function sentRows(lines: OpeningLine[]): number[] {
  return lines.flatMap((l, i) => (filled(l) ? [i] : []));
}

/** The errors of the sent lines (1-based) moved to their screen rows (1-based). */
export function errorsOnRows<T>(byLine: Record<number, T>, rows: readonly number[]): Record<number, T> {
  const out: Record<number, T> = {};
  for (const [n, e] of Object.entries(byLine)) {
    const row = rows[Number(n) - 1];
    if (row !== undefined) out[row + 1] = e;
  }
  return out;
}

/** An opening amount as typed: to the cent in SDG and in USD (N6 ruling, the server's amount/invalid); a negative one reaches the server (O40). */
export function amountProblem(text: string): "invalid" | null {
  const v = parseAmountInput(text);
  return v === null || (v.split(".")[1]?.length ?? 0) > 2 ? "invalid" : null;
}

/** The exact sum of the lines that parse (what the opening will put on the customer), to the cent; null when none parses. */
export function openingTotal(lines: OpeningLine[]): string | null {
  const xs = lines.filter((l) => l.amount.trim() !== "" && amountProblem(l.amount) === null)
    .map((l) => parseUnits(parseAmountInput(l.amount) as string, 2)).filter((v): v is bigint => v !== null);
  return xs.length === 0 ? null : unitsToFixed(xs.reduce((a, b) => a + b, BigInt(0)), 2);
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
