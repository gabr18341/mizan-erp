"use client";

import type { ActionResult } from "@/lib/actions/result";
import { useActionMutation } from "./useActionMutation";
import { useErrorMessages } from "./useErrorMessages";

/** useActionMutation plus the human error text and per-field messages every form needs. */
export function useActionForm<I, T>(action: (input: I) => Promise<ActionResult<T>>) {
  const mutation = useActionMutation(action);
  const { message, fieldErrors, network } = useErrorMessages();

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
    error: mutation.isError ? network : message(mutation.data),
    fields: fieldErrors(mutation.data),
  };
}
