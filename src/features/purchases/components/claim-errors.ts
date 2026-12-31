// What a refused claim, settlement or cancel says (T013 PR 3): the sentences of `purchases.claims.errors`, and for the rest those of the purchase forms.
// Loaded with the claim dialogs alone.
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import type { Currency } from "@/types/purchases";
import { day, money, qty } from "./format";
import { NO_PURCHASE_ERRORS, purchaseErrorsOf } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";

type Err = { field: string; code: string; line?: number } & Record<string, unknown>;
const DATES = new Set(["date", "note_date", "invoice_date", "claim_date"]);
const QTY = new Set(["ordered", "received", "short", "remaining"]);

export function claimErrorsOf(tc: ErrorsTranslator, tp: ErrorsTranslator, te: ErrorsTranslator, result: ActionResult<unknown>,
  { currency, taxed = false, shown, item, anyItem }: { currency: Currency; /** the claim has a tax: its amounts are said to be before it */ taxed?: boolean; shown: readonly string[]; /** an item's name by its id */ item?: (id: string) => string | undefined; /** when the screen does not know its name */ anyItem: string }): PurchaseErrors {
  if (result.ok) return NO_PURCHASE_ERRORS;
  const d = (result.detail ?? {}) as Record<string, unknown>;
  const banner = (form: string): PurchaseErrors => ({ ...NO_PURCHASE_ERRORS, form, refusal: result });
  if (result.code === "DOCUMENT_NOT_DRAFT") return banner(tc("changed"));
  if (result.code === "IN_USE" && typeof d.reason === "string") {
    const key = `inUse.${d.reason}${typeof d.type === "string" ? `_${d.type}` : ""}`;
    if (tc.has(key)) return banner(tc(key, { number: String(d.number ?? ""), numbers: Array.isArray(d.numbers) ? d.numbers.join(", ") : "", item: (typeof d.item_id === "string" ? item?.(d.item_id) : undefined) ?? anyItem }));
  }
  const errors = ((d.errors ?? []) as Err[]).filter((e) => e && tc.has(`${e.field}.${e.code}`));
  const rest = ((d.errors ?? []) as Err[]).filter((e) => !errors.includes(e));
  if (result.code !== "VALIDATION_FAILED" || errors.length === 0) return purchaseErrorsOf(tp, te, result, { currency, shown, itemName: item });
  const out: PurchaseErrors = rest.length > 0 ? purchaseErrorsOf(tp, te, { ...result, detail: { errors: rest } }, { currency, shown, itemName: item }) : { ...NO_PURCHASE_ERRORS, fields: {}, lines: {} };
  // the others are said in their own places: the general sentence of a form is for a refusal that has none
  const form: string[] = rest.some((e) => typeof e.line !== "number" && !shown.includes(e.field)) && out.form ? [out.form] : [];
  for (const e of errors) {
    const values = Object.fromEntries(Object.entries(e).filter(([k, v]) => k !== "field" && k !== "code" && (typeof v === "string" || typeof v === "number"))
      .map(([k, v]) => [k, DATES.has(k) ? day(String(v)) : QTY.has(k) ? qty(v as number) : k === "open" ? money(v as number, currency) : (v as string | number)]));
    const key = `${e.field}.${e.code}`, text = tc(taxed && tc.has(`${key}_tax`) ? `${key}_tax` : key, values);
    if (typeof e.line === "number") out.lines[e.line] = out.lines[e.line] ? `${out.lines[e.line]} · ${text}` : text;
    else if (shown.includes(e.field)) out.fields[e.field] = text;
    else form.push(text);
  }
  return { ...out, form: form.length > 0 ? [...new Set(form)].join(" · ") : te("VALIDATION_FAILED"), refusal: result };
}
