// The inventory settings' asked values (N-3). Pure, safe on the server and in the browser.

/** One control's change: the value asked, the server's value when it was asked, and whether the request is still in flight. */
export type Asked = { value: boolean; serverWas: boolean; inFlight: boolean };

/**
 * What a control shows. While its request is in flight: the asked value. Once saved: still the asked value until the page read carries
 * the server's change (a refresh caused by ANOTHER control's change does not carry it yet); then the server's value, which also shows a
 * later change made elsewhere. A refused change is removed by the caller, so the server's value shows again.
 */
export function shownValue(server: boolean, asked: Asked | undefined): boolean {
  if (!asked) return server;
  if (asked.inFlight) return asked.value;
  return server === asked.serverWas ? asked.value : server;
}

// ---------------------------------------------------------------- the reasons of manual stock vouchers (side task SV)
export type ReasonAccountOption = { id: string; code: string; nameAr: string; nameEn: string | null };
type AccountLike = ReasonAccountOption & { isGroup: boolean; isActive: boolean; currency: string; isControl: boolean; isCashBox: boolean; systemKey: string | null };
/** the system keys a reason may still point at (the T002 party-less counter accounts) */
const KEYS_ALLOWED = new Set(["inventory_loss", "inventory_adjust"]);

/**
 * A HELPFUL filter for the reason's account picker, never the rule: the database (private.stock_voucher_account_check) decides and its refusal
 * is always shown. It leaves out what can never be accepted (groups, stopped, not pounds, control, cash box, system-keyed accounts) so the
 * list is short; tax accounts and accounts the mappings use are not known here and get the database's refusal.
 */
export function reasonAccountOptions(accounts: AccountLike[]): ReasonAccountOption[] {
  return accounts
    .filter((a) => !a.isGroup && a.isActive && a.currency === "SDG" && !a.isControl && !a.isCashBox && (a.systemKey === null || KEYS_ALLOWED.has(a.systemKey)))
    .map(({ id, code, nameAr, nameEn }) => ({ id, code, nameAr, nameEn }))
    .sort((x, y) => x.code.localeCompare(y.code, "en", { numeric: true }));
}

/** An edit sends only what the person changed (a stale snapshot cannot take back another session's change). */
export function reasonChanges(row: { nameAr: string; nameEn: string | null; accountId?: string | null }, form: { nameAr: string; nameEn: string; accountId: string }):
  { nameAr?: string; nameEn?: string | null; accountId?: string | null } {
  const out: { nameAr?: string; nameEn?: string | null; accountId?: string | null } = {};
  if (form.nameAr.trim() !== row.nameAr) out.nameAr = form.nameAr.trim();
  const en = form.nameEn.trim() === "" ? null : form.nameEn.trim();
  if (en !== (row.nameEn ?? null)) out.nameEn = en;
  const acc = form.accountId === "" ? null : form.accountId;
  if (acc !== (row.accountId ?? null)) out.accountId = acc;
  return out;
}
