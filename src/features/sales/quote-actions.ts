"use server";

import { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { salesService } from "./service";
import { quoteIdSchema, quoteSchema, quoteStatusSchema, quoteValiditySchema } from "./schemas";

// The quote screen's actions (T004 follow-ups Task 9), a module apart from ./actions: a client page bundles a reference for every action of
// a "use server" module it imports, and the sale form (sales/new, at the edge of its budget) imports ./actions.
// Order per TRD 08 §2: zod first, then the session, then exactly one service call.
async function run<S extends z.ZodType, T>(schema: S, input: unknown, call: (data: z.output<S>) => Promise<ActionResult<T>>): Promise<ActionResult<T>> {
  const parsed = schema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await salesService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return call(parsed.data);
}

/** «احفظ العرض»: sales_quote_save with the form's request id (a retry of the same content finds the same quote). */
export async function saveQuoteAction(companyId: string, input: Omit<z.input<typeof quoteSchema>, "companyId">): Promise<ActionResult<{ id: string; number: string }>> {
  return run(quoteSchema, { ...input, companyId }, ({ companyId: c, ...rest }) => salesService.saveQuote(c, rest));
}

/** «أُرسل» / «قبله العميل» / «رفضه العميل»: sales_quote_save {id, status}. */
export async function setQuoteStatusAction(companyId: string, id: string, status: "sent" | "accepted" | "rejected"): Promise<ActionResult<null>> {
  return run(quoteStatusSchema, { companyId, id, status }, (d) => salesService.updateQuote(d.companyId, d.id, { status: d.status }));
}

/** «مدّد الصلاحية» (an expired quote before its conversion): sales_quote_save {id, valid_until}. */
export async function extendQuoteAction(companyId: string, id: string, validUntil: string): Promise<ActionResult<null>> {
  return run(quoteValiditySchema, { companyId, id, validUntil }, (d) => salesService.updateQuote(d.companyId, d.id, { validUntil: d.validUntil }));
}

/** «حوّله إلى فاتورة»: sales_quote_to_invoice, the new draft invoice's id. */
export async function convertQuoteAction(companyId: string, id: string): Promise<ActionResult<{ invoiceId: string }>> {
  return run(quoteIdSchema, { companyId, id }, (d) => salesService.convertQuote(d.companyId, d.id));
}
