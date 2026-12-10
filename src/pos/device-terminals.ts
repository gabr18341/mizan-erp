// Which terminals this browser is (TRD 04 §3 step 1): the till remembers, per terminal id, the company it belongs to under
// `mizan-pos-company:<terminalId>` in local storage (first written from the link's ?company=, read again on an offline reload). That
// key is the device's one memory of its terminal: the «نقطة البيع» page (nav round N2) writes it right after registering the device
// and reads it to show this device's state. The fingerprint sent to terminal_register is a random value kept only while its
// registration's answer is unknown (`mizan-pos-register:<companyId>`, below), so a lost answer is adopted, never registered twice.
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

// ---------------------------------------------------------------- a registration in flight (nav N2 round 1, I-1)
// The fingerprint of the attempt in progress is kept until the server's answer is known, so an answer lost on a bad line (or a reload
// while waiting) never leads to a second terminal: the next try sends the SAME fingerprint (the server answers DUPLICATE) and the page
// looks the terminal up by it and adopts it. This is not a record of which terminal the device is (that stays mizan-pos-company:<id>).
const attemptKey = (companyId: string) => `mizan-pos-register:${companyId}`;

/** The fingerprint of a registration whose answer was never received, or null. */
export function registrationInFlight(storage: Pick<Storage, "getItem">, companyId: string): string | null {
  const v = storage.getItem(attemptKey(companyId));
  return v && v.length <= 200 ? v : null;
}

/** The fingerprint to send: the one of the attempt in flight, else a new one, stored BEFORE the request leaves. */
export function startRegistration(storage: Pick<Storage, "getItem" | "setItem">, companyId: string, make: () => string): string {
  const cur = registrationInFlight(storage, companyId);
  if (cur) return cur;
  const fp = make();
  storage.setItem(attemptKey(companyId), fp);
  return fp;
}

/** The answer is known (registered, adopted, or refused for good): the attempt is over. */
export function endRegistration(storage: Pick<Storage, "removeItem">, companyId: string): void {
  storage.removeItem(attemptKey(companyId));
}

// ---------------------------------------------------------------- what the till's database still holds (round 1, I-3)
/**
 * What the till's local database (IndexedDB "mizan-pos-<companyId>", ONE per company, the outbox not keyed by terminal) says about
 * this device: the terminal it last opened and how many documents of it never reached the server (pending / sending). The till
 * uploads its whole outbox under the terminal id of the page it is opened on, so a device opened as a NEW terminal would send the
 * old terminal's queue under the new id. Read with the bare IndexedDB API (no Dexie on this page) and never creates the database:
 * when it does not exist, the open is aborted in its upgrade. Null when nothing can be read.
 */
export type TillLeftovers = { terminalId: string | null; unsent: number };

export function readTillLeftovers(idb: IDBFactory, companyId: string): Promise<TillLeftovers | null> {
  return new Promise((resolve) => {
    let req: IDBOpenDBRequest;
    try {
      req = idb.open(`mizan-pos-${companyId}`);
    } catch {
      return resolve(null);
    }
    req.onupgradeneeded = () => {
      // no such database: do not create one
      req.transaction?.abort();
    };
    req.onerror = (e) => { e.preventDefault(); resolve({ terminalId: null, unsent: 0 }); };
    req.onblocked = () => resolve(null);
    req.onsuccess = () => {
      const db = req.result;
      const done = (v: TillLeftovers | null) => { db.close(); resolve(v); };
      // the till upgrading its database (another tab) must not wait for this read
      db.onversionchange = () => db.close();
      if (!db.objectStoreNames.contains("meta") || !db.objectStoreNames.contains("outbox")) return done({ terminalId: null, unsent: 0 });
      try {
        const tx = db.transaction(["meta", "outbox"], "readonly");
        const meta = tx.objectStore("meta").get("terminal");
        const outbox = tx.objectStore("outbox");
        const byStatus = outbox.indexNames.contains("status") ? outbox.index("status") : null;
        const pending = byStatus ? byStatus.count("pending") : outbox.count();
        const sending = byStatus ? byStatus.count("sending") : null;
        tx.oncomplete = () => {
          const term = (meta.result as { value?: { id?: unknown } } | undefined)?.value;
          done({ terminalId: typeof term?.id === "string" ? term.id : null, unsent: (pending.result ?? 0) + (sending?.result ?? 0) });
        };
        tx.onerror = () => done(null);
        // aborted without an error event (the database closed by a version change, storage evicted): never leave the page waiting
        tx.onabort = () => done(null);
      } catch {
        done(null);
      }
    };
  });
}
