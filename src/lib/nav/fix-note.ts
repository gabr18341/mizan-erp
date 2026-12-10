// The banner shows a sentence; the generic renderer (ErrorAlert) shows the action that goes with it (nav round N3). The hook that
// turned a refusal into the sentence notes the refusal under it, so no form passes it by hand; the action itself (FixAction, loaded
// only when a refusal is on screen) works out from it which page fixes it. Tiny on purpose: every form page carries it.
import type { ActionResult } from "@/lib/actions/result";

const noted = new Map<string, ActionResult<unknown>>();

export function noteResult(text: string | null | undefined, result: ActionResult<unknown> | null | undefined): void {
  if (text && result && !result.ok) noted.set(text, result);
}

export const notedResult = (text: string | null | undefined): ActionResult<unknown> | undefined => (text ? noted.get(text) : undefined);
