"use client";

import { useTranslations } from "next-intl";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useActionMutation } from "./useActionMutation";
import { useErrorMessages } from "./useErrorMessages";

/** useActionMutation plus the human error text and per-field messages every form needs. */
export function useActionForm<I, T>(action: (input: I) => Promise<ActionResult<T>>, options: { failOffline?: boolean } = {}) {
  const mutation = useActionMutation(action, options);
  const { message, fieldErrors, network } = useErrorMessages();
  const te = useTranslations("errors");

  /** Resolves with the result, or undefined when the request itself failed (offline, server down). */
  async function submit(input: I): Promise<ActionResult<T> | undefined> {
    try {
      return await mutation.mutateAsync(input);
    } catch {
      return undefined;
    }
  }

  return {
    submit,
    pending: mutation.isPending,
    result: mutation.data,
    // a page older than the server's build calls action ids that no longer exist: say «reload», never a silent retry (E4-I9)
    error: mutation.isError ? (isStaleActionError(mutation.error) ? te("staleVersion") : network) : message(mutation.data),
    /** the request itself failed (offline, server down, or a page older than the server's build): `error` says which */
    requestFailed: mutation.isError,
    fields: fieldErrors(mutation.data),
    /** the server's refusal the error says (code and detail), for its fix action: <ErrorAlert error={error} refusal={refusal} /> (nav N3) */
    refusal: mutation.data && !mutation.data.ok ? mutation.data : null,
  };
}
