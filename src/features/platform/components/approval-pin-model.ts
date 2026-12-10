// The approval PIN (member_set_pin, company_members.pin_hash): the secret an approver types to approve a discount, a credit over the
// limit, a write-off or a transfer shortage on the back office. Distinct from the offline POS PIN (pos_pin_set). Pure mapping of the
// RPC's answer to a message key of settings.approvalPin (never the raw code, never the PIN).
import type { ActionResult } from "@/lib/actions/result";

export const APPROVAL_PIN = /^[0-9]{4,6}$/;

/**
 * Round 1, I-5 (owner ruling), served by migration 20270113000007 (nav round N4 item 7): member_set_pin sets a FIRST PIN only
 * (pin/already_set); an existing PIN is changed or cleared with the current one (member_change_pin); my_pin_status says which applies.
 */

/** Arabic-Indic and Persian digits typed on a phone keypad, as ASCII digits (the RPC accepts [0-9] only). */
export const asciiDigits = (s: string) => s.trim().replace(/[٠-٩۰-۹]/g, (d) => String((d.charCodeAt(0) & 0xf) % 10));

export function approvalPinMessage(r: ActionResult<unknown>): { key: string; ok: boolean } {
  if (r.ok) return { key: "saved", ok: true };
  if (r.code === "VALIDATION_FAILED") {
    const c = (r.detail as { errors?: { code?: unknown }[] } | undefined)?.errors?.[0]?.code;
    return { key: c === "same_as_pos_pin" ? "errors.same_as_pos_pin" : c === "already_set" ? "errors.already_set" : c === "not_set" ? "errors.not_set" : "errors.invalid", ok: false };
  }
  const known = ["RATE_LIMITED", "SUBSCRIPTION_READ_ONLY", "NOT_A_MEMBER", "NOT_AUTHENTICATED"];
  return { key: known.includes(r.code) ? `errors.${r.code}` : "errors.other", ok: false };
}

/**
 * member_change_pin's answer: {ok:true, has_pin} (changed, or cleared when has_pin is false); a wrong current PIN is an ok answer
 * {ok:false, code:'INVALID_PIN', locked_until?} (the lock also blocks approvals until it ends); raised errors as member_set_pin's.
 */
export function changePinMessage(r: ActionResult<unknown>): { key: string; ok: boolean; lockedUntil?: string } {
  if (!r.ok) return approvalPinMessage(r);
  const d = r.data as { ok?: unknown; has_pin?: unknown; locked_until?: unknown } | null;
  if (d?.ok === true) return { key: d.has_pin === false ? "cleared" : "changed", ok: true };
  if (typeof d?.locked_until === "string") return { key: "errors.locked", ok: false, lockedUntil: d.locked_until };
  return { key: "errors.wrongCurrent", ok: false };
}
