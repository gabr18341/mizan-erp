// Which terminals this browser is (TRD 04 §3 step 1): the till remembers, per terminal id, the company it belongs to under
// `mizan-pos-company:<terminalId>` in local storage (first written from the link's ?company=, read again on an offline reload). That
// key is the device's one memory of its terminal: the «نقطة البيع» page (nav round N2) writes it right after registering the device
// and reads it to show this device's state. No second mechanism, no fingerprint kept: the fingerprint sent to terminal_register is a
// random value used once (the server only needs it unique per company).
const PREFIX = "mizan-pos-company:";
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** The local-storage key that holds the company of a terminal on this device. */
export const terminalCompanyKey = (terminalId: string) => `${PREFIX}${terminalId}`;

type Store = Pick<Storage, "getItem" | "setItem" | "key" | "length">;

/** Records that this device is `terminalId` of `companyId` (the same value the till writes when opened from its link). */
export function rememberTerminal(storage: Store, terminalId: string, companyId: string): void {
  if (UUID.test(terminalId) && UUID.test(companyId)) storage.setItem(terminalCompanyKey(terminalId), companyId);
}

/** The terminal ids this device knows for `companyId`, in storage order (a device registered again after a revoke knows both). */
export function terminalsOnDevice(storage: Store, companyId: string): string[] {
  const ids: string[] = [];
  for (let i = 0; i < storage.length; i++) {
    const k = storage.key(i);
    if (!k || !k.startsWith(PREFIX)) continue;
    const id = k.slice(PREFIX.length);
    if (UUID.test(id) && storage.getItem(k) === companyId) ids.push(id);
  }
  return ids;
}
