"use client";

import { useMutation, useQueryClient } from "@tanstack/react-query";
import type { QueryKey } from "@tanstack/react-query";
import type { ActionResult } from "@/lib/actions/result";

/**
 * Wraps a Server Action returning ActionResult<T>. The result (ok or not) is returned to the caller
 * as data so the UI can branch on `code`; successful results invalidate the given query keys.
 * Message translation, PIN dialog and RATE_LIMITED wait UI are layered on later (TRD 05 §2).
 */
export function useActionMutation<I, T>(
  action: (input: I) => Promise<ActionResult<T>>,
  options: { invalidate?: QueryKey[] } = {},
) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: action,
    onSuccess: async (result) => {
      if (!result.ok) return;
      await Promise.all(
        (options.invalidate ?? []).map((queryKey) =>
          queryClient.invalidateQueries({ queryKey }),
        ),
      );
    },
  });
}
