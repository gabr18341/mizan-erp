"use client";

import Decimal from "decimal.js";
import { parseAmountInput } from "@/lib/money";

/**
 * What the server compares for a replay, normalised so that equal content gives an equal signature: the amount as a
 * number ("100", "100.00", "١٠٠" and "1,000.0" vs "1000" agree), ids and the date trimmed. An unparsable amount is
 * kept as typed (the server refuses it anyway).
 */
export function attemptSignature(p: { amount: string; ids?: (string | undefined)[]; date?: string; type?: string }): string {
  const parsed = parseAmountInput(p.amount ?? "");
  const amount = parsed === null ? (p.amount ?? "").trim() : new Decimal(parsed).toString();
  return JSON.stringify([p.type ?? "", amount, (p.ids ?? []).map((x) => (x ?? "").trim()), (p.date ?? "").trim()]);
}

/**
 * T002D: the same for a manual journal entry: what journal_save_draft compares for a replay (date, branch, and per line the
 * account, branch, side and amount), the amounts as numbers. Lines without an amount count as sent with none.
 */
export function journalSignature(p: { branchId: string; entryDate: string;
  lines: { accountId: string; debit?: string; credit?: string; branchId?: string }[] }): string {
  const num = (v: string | undefined) => {
    const parsed = parseAmountInput(v ?? "");
    return parsed === null ? (v ?? "").trim() : new Decimal(parsed).toString();
  };
  return JSON.stringify([p.branchId.trim(), p.entryDate.trim(),
    p.lines.map((l) => [l.accountId.trim(), (l.branchId ?? "").trim(), num(l.debit), num(l.credit)])]);
}

// The hook itself is shared (inventory uses it too) and carries no decimal.js.
export { isRequestConflict, useRequestId } from "@/lib/hooks/useRequestId";
