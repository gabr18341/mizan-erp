"use server";

import type { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import { accountingService } from "./service";
import {
  cancelVoucherSchema,
  cashAccountSchema,
  closePeriodSchema,
  closeYearSchema,
  createAccountSchema,
  deactivateAccountSchema,
  expenseSchema,
  journalSchema,
  mappingSchema,
  openingSchema,
  openingStateSchema,
  renameAccountSchema,
  reopenPeriodSchema,
  reverseJournalSchema,
  importAccountSchema,
  setExchangeRateSchema,
  taxSchema,
  taxKindCorrectSchema,
  undoOpeningSchema,
  voucherSchema,
} from "./schemas";

// Order per TRD 08 §2: zod first, then session, then exactly one service call. Not exported (a "use server" module
// may only export async functions).
async function run<S extends z.ZodType>(
  schema: S,
  input: unknown,
  call: (data: z.output<S>) => Promise<ActionResult<Json>>,
): Promise<ActionResult<Json>> {
  const parsed = schema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await accountingService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return call(parsed.data);
}

export async function setExchangeRateAction(input: z.input<typeof setExchangeRateSchema>) {
  return run(setExchangeRateSchema, input, accountingService.setExchangeRate);
}

export async function createAccountAction(input: z.input<typeof createAccountSchema>) {
  return run(createAccountSchema, input, accountingService.createAccount);
}

export async function renameAccountAction(input: z.input<typeof renameAccountSchema>) {
  return run(renameAccountSchema, input, accountingService.renameAccount);
}

export async function deactivateAccountAction(input: z.input<typeof deactivateAccountSchema>) {
  return run(deactivateAccountSchema, input, accountingService.deactivateAccount);
}

/** «مصروف استيراد يُوزَّع» on an account (import_account_set). */
export async function setImportAccountAction(input: z.input<typeof importAccountSchema>) {
  return run(importAccountSchema, input, accountingService.setImportAccount);
}

export async function saveJournalAction(input: z.input<typeof journalSchema>) {
  return run(journalSchema, input, accountingService.saveJournal);
}

export async function postJournalAction(input: z.input<typeof journalSchema>) {
  return run(journalSchema, input, accountingService.postJournal);
}

export async function reverseJournalAction(input: z.input<typeof reverseJournalSchema>) {
  return run(reverseJournalSchema, input, accountingService.reverseJournal);
}

export async function upsertCashAccountAction(input: z.input<typeof cashAccountSchema>) {
  return run(cashAccountSchema, input, accountingService.upsertCashAccount);
}

export async function postVoucherAction(input: z.input<typeof voucherSchema>) {
  return run(voucherSchema, input, accountingService.postVoucher);
}

export async function postExpenseAction(input: z.input<typeof expenseSchema>) {
  return run(expenseSchema, input, accountingService.postExpense);
}

export async function cancelVoucherAction(input: z.input<typeof cancelVoucherSchema>) {
  return run(cancelVoucherSchema, input, accountingService.cancelVoucher);
}

export async function closePeriodAction(input: z.input<typeof closePeriodSchema>) {
  return run(closePeriodSchema, input, accountingService.closePeriod);
}

export async function reopenPeriodAction(input: z.input<typeof reopenPeriodSchema>) {
  return run(reopenPeriodSchema, input, accountingService.reopenPeriod);
}

export async function closeYearAction(input: z.input<typeof closeYearSchema>) {
  return run(closeYearSchema, input, accountingService.closeYear);
}

export async function upsertTaxAction(input: z.input<typeof taxSchema>) {
  return run(taxSchema, input, accountingService.upsertTax);
}

export async function correctTaxKindAction(input: z.input<typeof taxKindCorrectSchema>) {
  return run(taxKindCorrectSchema, input, accountingService.correctTaxKind);
}

export async function validateOpeningAction(input: z.input<typeof openingSchema>) {
  return run(openingSchema, input, accountingService.validateOpening);
}

export async function applyOpeningAction(input: z.input<typeof openingSchema>) {
  return run(openingSchema, input, accountingService.applyOpening);
}

export async function undoOpeningAction(input: z.input<typeof undoOpeningSchema>) {
  return run(undoOpeningSchema, input, accountingService.undoOpening);
}

export async function openingStateAction(input: z.input<typeof openingStateSchema>) {
  return run(openingStateSchema, input, accountingService.openingState);
}

/** «غيّر الحساب» on the account mappings screen (account_mapping_set; nav round N4 item 2). */
export async function setMappingAction(input: z.input<typeof mappingSchema>) {
  return run(mappingSchema, input, accountingService.setMapping);
}
