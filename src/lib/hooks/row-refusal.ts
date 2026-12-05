import type { ActionResult } from "@/lib/actions/result";

/**
 * The refusal banner of a screen whose row actions (stop, restart, make default) and dialogs share ONE banner. It is state of its own, fed
 * only by the answers of the actions: a refusal stays until a LATER action starts or succeeds, and is never read back from a mutation's
 * last result (which would show an old refusal beside a newer success).
 */
export type RowRefusal = { refused: ActionResult<unknown> | null; offline: boolean };
export type RowRefusalEvent = { type: "start" } | { type: "done"; result: ActionResult<unknown> | undefined };
export const NO_REFUSAL: RowRefusal = { refused: null, offline: false };

export function rowRefusalReducer(state: RowRefusal, ev: RowRefusalEvent): RowRefusal {
  if (ev.type === "start") return NO_REFUSAL;
  // undefined = the request itself failed (offline, server down)
  if (ev.result === undefined) return { refused: null, offline: true };
  return ev.result.ok ? NO_REFUSAL : { refused: ev.result, offline: false };
}
