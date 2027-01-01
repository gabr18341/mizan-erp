// What a refused distribution, edit or cancel says (T013 PR 4a): the sentences of `purchases.distributions.errors`; for the rest those of the purchase forms. Loaded with the window alone.
import { errorMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { day, money } from "./format";

type Err = { field: string; code: string; line?: number } & Record<string, unknown>;
export type DistributionErrors = { form: string | null; date?: string; reason?: string; notes?: string; /** by the place of the expense, from 1 */ lines: Record<number, string>; /** the first open day, when the one chosen is closed */ firstOpen?: string; refusal: ActionResult<unknown> | null };
export const NO_DISTRIBUTION_ERRORS: DistributionErrors = { form: null, lines: {}, refusal: null };
const DATES = new Set(["date", "note_date", "invoice_date"]), MONEY = new Set(["remaining", "balance", "sum", "amount"]);

export function distributionErrorsOf(t: ErrorsTranslator, te: ErrorsTranslator, result: ActionResult<unknown>, item?: (id: string) => string | undefined): DistributionErrors {
  if (result.ok) return NO_DISTRIBUTION_ERRORS;
  const d = (result.detail ?? {}) as Record<string, unknown>;
  const form = (text: string): DistributionErrors => ({ ...NO_DISTRIBUTION_ERRORS, form: text, refusal: result });
  if (result.code === "DOCUMENT_NOT_DRAFT") return form(t("changed"));
  if (result.code === "PERIOD_CLOSED") return form(t("todayClosed"));
  if (result.code === "IN_USE" && typeof d.reason === "string") {
    const key = `inUse.${d.reason}${d.fixed ? "_fixed" : d.settled ? "_settled" : ""}`;
    if (t.has(key)) return form(t(key, { number: String(d.number ?? ""), item: (typeof d.item_id === "string" ? item?.(d.item_id) : undefined) ?? t("theseGoods") }));
  }
  const errors = (Array.isArray(d.errors) ? (d.errors as Err[]) : []).filter((e) => e && t.has(`${e.field}.${e.code}`));
  if (result.code !== "VALIDATION_FAILED" || errors.length === 0) return form(errorMessage(te, result) ?? te("UNKNOWN"));
  const out: DistributionErrors = { form: null, lines: {}, refusal: result };
  const rest: string[] = [];
  for (const e of errors) {
    const values = Object.fromEntries(Object.entries(e).filter(([k, v]) => k !== "field" && k !== "code" && (typeof v === "string" || typeof v === "number"))
      .map(([k, v]) => [k, DATES.has(k) || k === "first_open" ? day(String(v)) : MONEY.has(k) ? money(v as number) : (v as string | number)]));
    const text = t(e.code === "period_closed" && !e.first_open ? "distribution_date.period_closed_none" : `${e.field}.${e.code}`, values);
    if (e.field === "sources" && typeof e.line === "number") out.lines[e.line] = out.lines[e.line] ? `${out.lines[e.line]} · ${text}` : text;
    else if (e.field === "distribution_date") { out.date = text; if (typeof e.first_open === "string") out.firstOpen = e.first_open; }
    else if (e.field === "reason") out.reason = text;
    else if (e.field === "notes") out.notes = text;
    else rest.push(text);
  }
  // an edit shows no date to put it beside: the caller says it above
  return { ...out, form: rest.length > 0 ? [...new Set(rest)].join(" · ") : null };
}
