"use client";

import { useMutation, useQueryClient } from "@tanstack/react-query";
import type { QueryKey } from "@tanstack/react-query";
import type { ActionResult } from "@/lib/actions/result";
import { leaveByDocument } from "@/lib/actions/two-step";
import { closedHref, isClosed } from "@/lib/actions/closed-session";

/**
 * Wraps a Server Action returning ActionResult<T>. The result (ok or not) is returned to the caller
 * as data so the UI can branch on `code`; successful results invalidate the given query keys.
 * Message translation, PIN dialog and RATE_LIMITED wait UI are layered on later (TRD 05 §2).
 */
export function useActionMutation<I, T>(
  action: (input: I) => Promise<ActionResult<T>>,
  options: {
    invalidate?: QueryKey[];
    /**
     * true = sent though the browser says it is offline, so it fails at once and the form says so. Without it a mutation made offline waits, pending, until
     * the network is back: a field that is off while it waits would stay off without a word.
     */
    failOffline?: boolean;
  } = {},
) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: action,
    ...(options.failOffline ? { networkMode: "always" as const } : {}),
    onSuccess: async (result) => {
      if (!result.ok) {
        // T010: this device's session was closed elsewhere: nothing on this page can be saved until he signs in again
        if (isClosed(result)) leaveByDocument(closedHref(window.location.pathname + window.location.search), window.location);
        return;
      }
      await Promise.all(
        (options.invalidate ?? []).map((queryKey) =>
          queryClient.invalidateQueries({ queryKey }),
        ),
      );
    },
  });
}
