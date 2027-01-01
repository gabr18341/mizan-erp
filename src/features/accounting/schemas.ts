import { z } from "zod";
import { cashConfirmSchema } from "@/lib/actions/cash-confirm-schema";
import { parseAmountInput } from "@/lib/money";
import { branchParams } from "@/lib/branch/current-branch";
import { CORRECTABLE_TAX_KINDS, TAX_KINDS, taxKindRateAgree } from "@/types/accounting";

// Light UX-level validation, shared by forms and Actions. The RPCs remain the authority (TRD 08 §2).
// Amount and rate fields are typed text: Arabic digits and separators are accepted ("٢٬٦٥٠" -> "2650") and the
// parsed value travels as an ASCII decimal string (Review Focus 5).

const text = (max: number) => z.string().trim().min(1).max(max);
const optionalText = (max: number) => z.string().trim().max(max).optional();
const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);

/** A positive decimal typed by a person, at most `scale` decimals and below `max`; output = ASCII decimal string. */
export function decimalText(scale: number, opts: { max?: number; allowZero?: boolean } = {}) {
  return z
    .string()
    .trim()
    .min(1)
    .transform((s, ctx) => {
      const v = parseAmountInput(s);
      const decimals = v?.split(".")[1]?.length ?? 0;
      const n = v === null ? NaN : Number(v);
      const bad =
        v === null ||
        v.startsWith("-") ||
        decimals > scale ||
        !(opts.allowZero ? n >= 0 : n > 0) ||
        n >= (opts.max ?? 1_000_000_000_000);
      if (bad) {
        ctx.addIssue({ code: "custom", message: "invalid" });
        return z.NEVER;
      }
      return v;
    });
}

/**
 * Same as decimalText but an empty string, or a parsed zero ("0", "0.00", "٠"), means "no amount" (the other side of
 * a journal line or an opening row: pasted sheets often carry 0 there, and the RPC treats 0 as an absent side).
 */
export const optionalAmount = (scale: number) =>
  z
    .union([
      z.literal("").transform(() => undefined),
      decimalText(scale, { allowZero: true }).transform((v) => (Number(v) === 0 ? undefined : v)),
    ])
    .optional();

// ------------------------------------------------------------------ chart of accounts

export const createAccountSchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(),
  parentId: z.uuid(),
  code: z.string().trim().regex(/^[0-9]{1,20}$/),
  nameAr: text(120),
  nameEn: optionalText(120),
  isGroup: z.boolean(),
  normalBalance: z.enum(["debit", "credit"]),
  type: z.enum(["asset", "liability", "equity", "revenue", "expense"]),
});
export type CreateAccountInput = z.infer<typeof createAccountSchema>;

export const renameAccountSchema = z.object({
  companyId: z.uuid(),
  id: z.uuid(),
  nameAr: text(120),
  // null clears the English name
  nameEn: optionalText(120).nullable(),
});
export type RenameAccountInput = z.infer<typeof renameAccountSchema>;

export const deactivateAccountSchema = z.object({ companyId: z.uuid(), accountId: z.uuid() });
export type DeactivateAccountInput = z.infer<typeof deactivateAccountSchema>;
export const importAccountSchema = z.object({ companyId: z.uuid(), accountId: z.uuid(), basis: z.enum(["value", "quantity", "weight"]).nullable() });
export type ImportAccountInput = z.infer<typeof importAccountSchema>;

// ------------------------------------------------------------------ exchange rate

export const setExchangeRateSchema = z.object({
  companyId: z.uuid(),
  currency: z.literal("USD").default("USD"),
  rate: decimalText(8),
});
export type SetExchangeRateInput = z.infer<typeof setExchangeRateSchema>;

// ------------------------------------------------------------------ journals

export const journalLineSchema = z.object({
  accountId: z.uuid(),
  debit: optionalAmount(4),
  credit: optionalAmount(4),
  memo: optionalText(500),
  branchId: z.uuid().optional(),
});

export const journalSchema = z.object({
  companyId: z.uuid(),
  id: z.uuid().optional(),
  /** the version of that draft the form holds */
  version: z.string().max(40).optional(),
  branchId: z.uuid(),
  entryDate: date,
  description: optionalText(500),
  lines: z.array(journalLineSchema).max(1000),
  /** T002D: idempotency key of a NEW manual entry's save (ignored by the RPC together with id). */
  requestId: z.uuid().optional(),
  cashConfirm: cashConfirmSchema,
});
export type JournalInput = z.infer<typeof journalSchema>;

export const reverseJournalSchema = z.object({ companyId: z.uuid(), entryId: z.uuid(), reason: text(400), cashConfirm: cashConfirmSchema });
export type ReverseJournalInput = z.infer<typeof reverseJournalSchema>;

// ------------------------------------------------------------------ cash boxes and vouchers

export const cashAccountSchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(),
  id: z.uuid().optional(),
  kind: z.enum(["cash", "bank"]),
  branchId: z.uuid().optional(),
  currency: z.enum(["SDG", "USD"]).optional(),
  name: text(120),
  nameEn: optionalText(120),
  isActive: z.boolean().optional(),
});
export type CashAccountInput = z.infer<typeof cashAccountSchema>;

export const voucherSchema = z
  .object({
    companyId: z.uuid(),
    /** A draft left by an earlier attempt whose posting failed: it is updated instead of creating another one. */
    id: z.uuid().optional(),
    /** the version of that draft the form holds */
    version: z.string().max(40).optional(),
    /** Idempotency key of this attempt (the form keeps it across retries of the same content): see voucher_save_draft. */
    requestId: z.uuid().optional(),
    type: z.enum(["receipt", "payment", "transfer"]),
    voucherDate: date.optional(),
    cashAccountId: z.uuid(),
    toCashAccountId: z.uuid().optional(),
    counterAccountId: z.uuid().optional(),
    amount: decimalText(4),
    /** T009: who was paid or who paid; never on a transfer */
    counterpartyName: optionalText(200),
    reference: optionalText(120),
    notes: optionalText(500),
    cashConfirm: cashConfirmSchema,
  })
  .refine((v) => (v.type === "transfer" ? !!v.toCashAccountId : !!v.counterAccountId), {
    path: ["counterAccountId"],
    message: "required",
  });
export type VoucherInput = z.infer<typeof voucherSchema>;

export const expenseSchema = z.object({
  companyId: z.uuid(),
  id: z.uuid().optional(),
  /** the version of that draft the form holds */
  version: z.string().max(40).optional(),
  requestId: z.uuid().optional(),
  cashAccountId: z.uuid(),
  categoryAccountId: z.uuid(),
  amount: decimalText(4),
  counterpartyName: optionalText(200),
  notes: optionalText(500),
  cashConfirm: cashConfirmSchema,
});
export type ExpenseInput = z.infer<typeof expenseSchema>;

export const cancelVoucherSchema = z.object({ companyId: z.uuid(), voucherId: z.uuid(), reason: text(400), cashConfirm: cashConfirmSchema });
export type CancelVoucherInput = z.infer<typeof cancelVoucherSchema>;

// ------------------------------------------------------------------ periods

export const closePeriodSchema = z.object({ companyId: z.uuid(), periodId: z.uuid() });
export type ClosePeriodInput = z.infer<typeof closePeriodSchema>;

export const reopenPeriodSchema = z.object({ companyId: z.uuid(), periodId: z.uuid(), reason: text(500) });
export type ReopenPeriodInput = z.infer<typeof reopenPeriodSchema>;

export const closeYearSchema = z.object({ companyId: z.uuid(), yearId: z.uuid() });
export type CloseYearInput = z.infer<typeof closeYearSchema>;

// ------------------------------------------------------------------ taxes

export const taxSchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(),
  id: z.uuid().optional(),
  nameAr: text(120),
  rate: decimalText(4, { max: 100.00001, allowZero: true }).refine((v) => Number(v) <= 100, { message: "invalid" }),
  isInclusive: z.boolean(),
  // null = the default mapping (tax_output / tax_input)
  accountOut: z.uuid().nullable(),
  accountIn: z.uuid().nullable(),
  isActive: z.boolean().optional(),
  // T006 M1: absent = unchanged on update, standard on create (the RPC's rule)
  kind: z.enum(TAX_KINDS).optional(),
}).refine((v) => !v.kind || taxKindRateAgree(v.kind, v.rate), { path: ["rate"], message: "kind_not_zero" });
export type TaxInput = z.infer<typeof taxSchema>;

/** tax_kind_correct (T007 Task 4, T7-A2): a legacy 0% tax becomes exempt or zero-rated, once, with a reason (1..400 after trimming). */
export const taxKindCorrectSchema = z.object({
  companyId: z.uuid(),
  taxId: z.uuid(),
  kind: z.enum(CORRECTABLE_TAX_KINDS),
  reason: text(400),
});
export type TaxKindCorrectInput = z.infer<typeof taxKindCorrectSchema>;

/** account_mapping_set (nav round N4 item 2): a system key, its account, and a branch (null = the company default). */
export const mappingSchema = z.object({
  companyId: z.uuid(),
  key: z.string().regex(/^[a-z_]{1,40}$/),
  accountId: z.uuid(),
  branchId: z.uuid().nullable(),
});
export type MappingInput = z.infer<typeof mappingSchema>;

// ------------------------------------------------------------------ opening balances

export const openingRowSchema = z.object({
  accountCode: z.string().trim().regex(/^[0-9]{1,20}$/),
  branch: optionalText(40),
  debit: optionalAmount(4),
  credit: optionalAmount(4),
});

/**
 * One batch of an opening-balances import (T002 follow-up B): the RPC takes {import_id, batch_no, batch_count, rows}.
 * The screen splits the list into batches of at most 900 rows (opening-import.ts); 1000 is the engine's cap per entry.
 */
export const openingSchema = z.object({
  companyId: z.uuid(),
  importId: z.uuid(),
  batchNo: z.number().int().min(1).max(50),
  batchCount: z.number().int().min(1).max(50),
  rows: z.array(openingRowSchema).min(1).max(1000),
}).refine((v) => v.batchNo <= v.batchCount, { path: ["batchNo"], message: "invalid" });
export type OpeningInput = z.infer<typeof openingSchema>;

/** T002D: a fresh read of the opening-import state (the owner's undo dialog announces the year it will reverse). */
export const openingStateSchema = z.object({ companyId: z.uuid() });
export type OpeningStateInput = z.infer<typeof openingStateSchema>;

export const undoOpeningSchema = z.object({ companyId: z.uuid(), reason: text(500) });
export type UndoOpeningInput = z.infer<typeof undoOpeningSchema>;

// ------------------------------------------------------------------ reports (query string)

export const reportFiltersSchema = z.object({
  from: date.optional(),
  to: date.optional(),
  asOf: date.optional(),
  branchIds: z.array(z.uuid()).max(100).optional(),
  byBranch: z.boolean().optional(),
  level: z.number().int().min(1).max(20).optional(),
  accountId: z.uuid().optional(),
  limit: z.number().int().min(1).max(500).optional(),
  after: z.object({ entry_date: date, number: z.string().max(60), line_no: z.number().int().min(1) }).optional(),
});

/** Reads report filters from URL search params (pages and the export route share it). Bad values are dropped. */
export function filtersFromSearch(sp: URLSearchParams | Record<string, string | string[] | undefined>) {
  const get = (k: string): string | undefined => {
    if (sp instanceof URLSearchParams) return sp.get(k) ?? undefined;
    const v = sp[k];
    return Array.isArray(v) ? v[0] : v;
  };
  const after = get("after_date") && get("after_number") && get("after_line")
    ? { entry_date: get("after_date")!, number: get("after_number")!, line_no: Number(get("after_line")) }
    : undefined;
  const raw = {
    from: get("from") || undefined,
    to: get("to") || undefined,
    asOf: get("as_of") || undefined,
    // the same reader as the shell's current branch (R42)
    branchIds: branchParams(sp).length ? branchParams(sp) : undefined,
    byBranch: get("by_branch") === "1" ? true : undefined,
    level: get("level") ? Number(get("level")) : undefined,
    accountId: get("account") || undefined,
    after,
  };
  // Drop each invalid key instead of failing the whole page.
  const out: Record<string, unknown> = {};
  const shape = reportFiltersSchema.shape;
  for (const [k, v] of Object.entries(raw)) {
    if (v === undefined) continue;
    const r = shape[k as keyof typeof shape].safeParse(v);
    if (r.success) out[k] = r.data;
  }
  return out as z.infer<typeof reportFiltersSchema>;
}
