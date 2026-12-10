// The approval PIN (member_set_pin, company_members.pin_hash): the secret an approver types to approve a discount, a credit over the
// limit, a write-off or a transfer shortage on the back office. Distinct from the offline POS PIN (pos_pin_set). Pure mapping of the
// RPC's answer to a message key of settings.approvalPin (never the raw code, never the PIN).
import type { ActionResult } from "@/lib/actions/result";

export const APPROVAL_PIN = /^[0-9]{4,6}$/;

/**
 * Round 1, I-5 (owner ruling): changing an EXISTING approval PIN will need the current one. A coming migration keeps member_set_pin for
 * a first PIN only and adds member_change_pin(p_company_id, p_current_pin, p_new_pin), an owner's «امسح رمز الموافقات», and
 * my_pin_status. None exists yet, so this stays off: the page asks no current PIN and warns to set the PIN only on one's own device.
 * Wiring the change = turn this on, call the change action when my_pin_status says a PIN exists, map its INVALID_PIN / locked answer.
 */
export const ASK_CURRENT_APPROVAL_PIN = false;

/** Arabic-Indic and Persian digits typed on a phone keypad, as ASCII digits (the RPC accepts [0-9] only). */
export const asciiDigits = (s: string) => s.trim().replace(/[٠-٩۰-۹]/g, (d) => String((d.charCodeAt(0) & 0xf) % 10));

export function approvalPinMessage(r: ActionResult<unknown>): { key: string; ok: boolean } {
  if (r.ok) return { key: "saved", ok: true };
  if (r.code === "VALIDATION_FAILED") {
    const c = (r.detail as { errors?: { code?: unknown }[] } | undefined)?.errors?.[0]?.code;
    return { key: c === "same_as_pos_pin" ? "errors.same_as_pos_pin" : "errors.invalid", ok: false };
  }
  const known = ["RATE_LIMITED", "SUBSCRIPTION_READ_ONLY", "NOT_A_MEMBER", "NOT_AUTHENTICATED"];
  return { key: known.includes(r.code) ? `errors.${r.code}` : "errors.other", ok: false };
}
