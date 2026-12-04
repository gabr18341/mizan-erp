"use client";

import { useRef } from "react";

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
