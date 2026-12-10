// One upload at a time across the tabs of a browser (E3-I1): two tabs on the till, or two `online` events, must never send the same
// documents together. navigator.locks (Web Locks) when the browser has it; otherwise a lease row in the device's `meta` store,
// claimed inside a Dexie rw transaction (IndexedDB serialises those across tabs) and renewed while the run goes on.
import { uuidv7 } from "./ids";
import { getMeta, setMeta } from "./local-repository";
import type { PosDb } from "./local-repository";

/** Runs fn while holding the company's upload lock; null (fn not run) when another tab or run holds it. */
export type SyncLock = <T>(fn: (renew: () => Promise<void>) => Promise<T>) => Promise<T | null>;

type Lease = { owner: string; until: number };
const LEASE_KEY = "syncLease";
/** longer than the longest single backoff wait (300 s + 20% jitter); the worker also renews it before every attempt (round 1, m1) */
export const LEASE_MS = 600_000;

type LockManagerLike = {
  request: (name: string, options: { ifAvailable: boolean }, cb: (lock: unknown) => Promise<unknown>) => Promise<unknown>;
};

export function createSyncLock({ db, name, locks, now = () => Date.now(), owner = uuidv7() }: {
  db: PosDb;
  name: string;
  /** navigator.locks; null forces the lease (tests, old browsers) */
  locks?: LockManagerLike | null;
  now?: () => number;
  owner?: string;
}): SyncLock {
  const manager = locks === undefined ? ((globalThis.navigator as { locks?: LockManagerLike } | undefined)?.locks ?? null) : locks;

  if (manager) {
    return async <T,>(fn: (renew: () => Promise<void>) => Promise<T>) => {
      let ran = false;
      let out: T | null = null;
      await manager.request(name, { ifAvailable: true }, async (lock) => {
        if (!lock) return;
        ran = true;
        out = await fn(async () => {});
      });
      return ran ? out : null;
    };
  }

  async function claim(): Promise<boolean> {
    return db.transaction("rw", db.meta, async () => {
      const l = await getMeta<Lease>(db, LEASE_KEY);
      if (l && l.owner !== owner && l.until > now()) return false;
      await setMeta(db, LEASE_KEY, { owner, until: now() + LEASE_MS });
      return true;
    });
  }
  async function release(): Promise<void> {
    await db.transaction("rw", db.meta, async () => {
      const l = await getMeta<Lease>(db, LEASE_KEY);
      if (l?.owner === owner) await db.meta.delete(LEASE_KEY);
    });
  }
  return async <T,>(fn: (renew: () => Promise<void>) => Promise<T>) => {
    if (!(await claim())) return null;
    try {
      return await fn(async () => {
        await claim();
      });
    } finally {
      await release();
    }
  };
}
