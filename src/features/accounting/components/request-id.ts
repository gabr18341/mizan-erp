"use client";

import { useRef } from "react";

/**
 * The idempotency key of a form's save-and-post (`request_id` of voucher_save_draft). One key is kept across retries of
 * the SAME content, so a retry after a lost response finds the voucher the first attempt created instead of making a
 * second one. A new key is used when what the server compares (type, amount, accounts, party, date) changed since the
 * last attempt, and after every success (reset) or conflict.
 */
export function useRequestId() {
  const state = useRef<{ id: string; sig?: string } | null>(null);
  const current = () => (state.current ??= { id: crypto.randomUUID() });
  return {
    /** The key for an attempt whose compared fields are summed up by `signature`. */
    forAttempt(signature: string): string {
      const s = current();
      if (s.sig !== undefined && s.sig !== signature) state.current = { id: crypto.randomUUID() };
      const next = current();
      next.sig = signature;
      return next.id;
    },
    /** Start over with a fresh key (after a success, or when the server reported a conflict). */
    reset() {
      state.current = { id: crypto.randomUUID() };
    },
  };
}

/** True when a failed result is the server's "this request id was used for different content" answer. */
export function isRequestConflict(result: { ok: boolean; detail?: unknown } | undefined): boolean {
  if (!result || result.ok) return false;
  const errors = (result.detail as { errors?: { field: string; code: string }[] } | undefined)?.errors;
  return !!errors?.some((e) => e.field === "request_id" && e.code === "conflict");
}
