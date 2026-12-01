"use client";

import Decimal from "decimal.js";
import { useRef } from "react";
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

/**
 * The idempotency key of a form's save-and-post (`request_id` of voucher_save_draft). One key is kept per content
 * (signature, see attemptSignature) until a success or a conflict: a retry of the same content -- also after the user
 * changed something and changed it back -- sends the key the first attempt used, so a lost response is found again
 * instead of making a second voucher. Different content gets its own key.
 */
export function useRequestId() {
  const keys = useRef<Map<string, string>>(new Map());
  return {
    /** The key for an attempt whose compared fields are summed up by `signature`. */
    forAttempt(signature: string): string {
      let id = keys.current.get(signature);
      if (id === undefined) {
        id = crypto.randomUUID();
        keys.current.set(signature, id);
      }
      return id;
    },
    /** Start over with fresh keys (after a success, or when the server reported a conflict). */
    reset() {
      keys.current = new Map();
    },
  };
}

/** True when a failed result is the server's "this request id was used for different content" answer. */
export function isRequestConflict(result: { ok: boolean; detail?: unknown } | undefined): boolean {
  if (!result || result.ok) return false;
  const errors = (result.detail as { errors?: { field: string; code: string }[] } | undefined)?.errors;
  return !!errors?.some((e) => e.field === "request_id" && e.code === "conflict");
}
