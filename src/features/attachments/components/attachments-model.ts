import { errorMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";

/** Who may add to a document and remove from it, as the two RPCs judge (20270123000023 D, E): the page shows only what the server would take. */
export function attachmentRights(d: { type: "sales" | "quote" | "purchase"; status: string; /** the member wrote the document */ mine: boolean },
  can: { write: boolean; cancel: boolean }): { add: boolean; remove: boolean } {
  if (d.status === "cancelled") return { add: false, remove: false };
  // a draft of another member is his, or whoever may cancel it; a quote has no such rule
  const add = can.write && (d.type === "quote" || d.status !== "draft" || d.mine || can.cancel);
  const open = d.status === "draft" || (d.type === "quote" && d.status === "sent");
  return { add, remove: open ? add : can.cancel };
}

/** The sentence of a refusal: the attachments' own words for what they alone can be refused for, else the shared ones. */
export function attachmentError(t: ErrorsTranslator, te: ErrorsTranslator, res: ActionResult<unknown>): string | null {
  if (res.ok) return null;
  const e = (res.detail as { errors?: { field?: string; code?: string }[] } | undefined)?.errors?.[0];
  const key = `error.${e?.field}_${e?.code}`;
  if (res.code === "VALIDATION_FAILED" && e && t.has(key)) return t(key);
  return errorMessage(te, res) ?? te("UNKNOWN");
}
