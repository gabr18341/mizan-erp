// The device's link to the server (TRD 04 §3, §5): the first load (bootstrap, again after 7 days), the delta on events only (a shift
// opens, the network comes back, the page becomes visible; at most one a minute), and the upload of the outbox after every sale and
// whenever the network is back (one upload at a time across tabs). Holds what the status bar shows: online, the documents waiting,
// the ones the server rejected or holds for review, a device that must stop selling (blocked), and an update of the app that is ready.
import type { ActionResult } from "@/lib/actions/result";
import { createRefreshTriggers } from "./events";
import {
  adoptServerShift,
  clearBlocked,
  getBlocked,
  getMeta,
  openPosDb,
  purgeSynced,
  saveBootstrap,
  saveDelta,
  setBlocked,
  setMeta,
  unparkOutbox,
} from "./local-repository";
import type { PosDb } from "./local-repository";
import { BLOCK_CODES, WIPE_CODES } from "./protocol";
import type { SyncBatch, SyncResponse } from "./protocol";
import { createSyncLock } from "./sync-lock";
import { createSyncWorker } from "./sync-worker";
import type { PosBootstrap, PosCommon, PosDelta } from "./types";

const REBOOTSTRAP_MS = 7 * 86_400_000;
/** another tab held the upload lock: try again after this */
const BUSY_RETRY_MS = 5_000;

export type TerminalStatus = {
  phase: "loading" | "ready" | "needs_online" | "failed";
  /** the error code of a failed first load (TERMINAL_NOT_ACTIVE, NOT_A_MEMBER ...) */
  error?: string;
  online: boolean;
  syncing: boolean;
  pending: number;
  /** refused by the server, or parked on the device */
  rejected: number;
  /** posted but held for the manager's review */
  review: number;
  /** the last upload stopped on an error no retry fixes */
  stopped?: string;
  /** selling stopped: the server said the terminal, the member, the session or the subscription is no longer valid */
  blocked?: string;
  /** a new version of the app is on the server (a stale server action): reload when the till is idle */
  updateReady?: boolean;
  /** navigator.storage.persist(): false = the browser may evict the device's data (the cashier is told) */
  persisted?: boolean | null;
  /** bumped whenever the reference data changed (bootstrap, delta, a block): the screens read it again */
  dataVersion: number;
};

type StorageLike = { persist?: () => Promise<boolean>; persisted?: () => Promise<boolean> };

export type TerminalDeps = {
  companyId: string;
  terminalId: string;
  send: (batch: SyncBatch) => Promise<ActionResult<SyncResponse>>;
  win?: Window;
  fetchJson?: (url: string) => Promise<ActionResult<unknown>>;
  now?: () => Date;
  /** navigator.locks (null = the IndexedDB lease) */
  locks?: Parameters<typeof createSyncLock>[0]["locks"];
  storage?: StorageLike | null;
};

async function defaultFetch(url: string): Promise<ActionResult<unknown>> {
  const r = await fetch(url, { credentials: "same-origin", cache: "no-store" });
  return (await r.json()) as ActionResult<unknown>;
}

export function createTerminal({ companyId, terminalId, send, win = window, fetchJson = defaultFetch, now = () => new Date(), locks, storage }: TerminalDeps) {
  const db: PosDb = openPosDb(companyId);
  let status: TerminalStatus = { phase: "loading", online: win.navigator.onLine, syncing: false, pending: 0, rejected: 0, review: 0, dataVersion: 0 };
  const listeners = new Set<(s: TerminalStatus) => void>();
  const set = (patch: Partial<TerminalStatus>) => {
    status = { ...status, ...patch };
    for (const l of listeners) l(status);
  };
  const changed = () => set({ dataVersion: status.dataVersion + 1 });

  // a retry wait ends at once when the network comes back (the worker does not sit out a 5-minute backoff)
  const sleep = (ms: number) => new Promise<void>((resolve) => {
    const t = setTimeout(done, ms);
    function done() {
      clearTimeout(t);
      win.removeEventListener("online", done);
      resolve();
    }
    win.addEventListener("online", done);
  });
  const lock = createSyncLock({ db, name: `mizan-pos-sync-${companyId}`, locks, now: () => now().getTime() });
  const worker = createSyncWorker({ db, send, sleep, now, lock, isOnline: () => win.navigator.onLine });
  const q = (extra = "") => `?company=${encodeURIComponent(companyId)}&terminal=${encodeURIComponent(terminalId)}${extra}`;
  let busyTimer: ReturnType<typeof setTimeout> | null = null;

  async function counts() {
    const [pending, rejected, review] = await Promise.all([
      db.outbox.where("status").anyOf("pending", "sending").count(),
      db.outbox.where("status").equals("rejected").count(),
      db.outbox.where("status").equals("synced").filter((r) => (r.reviewCodes?.length ?? 0) > 0).count(),
    ]);
    set({ pending, rejected, review });
  }

  /** a server answer that stops selling (BLOCK_CODES); the revoked terminal / removed member also forgets members and customers */
  async function block(code: string) {
    await setBlocked(db, code, now().toISOString(), WIPE_CODES.has(code));
    set({ blocked: code });
    changed();
  }

  /** a successful contact: whatever blocked the device is over */
  async function unblock() {
    if (!status.blocked && !(await getBlocked(db))) return;
    await clearBlocked(db);
    set({ blocked: undefined });
    changed();
  }

  /** true = saved; else the error code */
  async function bootstrap(): Promise<true | string> {
    const r = await fetchJson(`/api/pos/bootstrap${q()}`);
    if (!r.ok) {
      if (BLOCK_CODES.has(r.code)) await block(r.code);
      return r.code;
    }
    const data = r.data as PosBootstrap & { me?: string };
    await saveBootstrap(db, data, now().toISOString());
    await setMeta(db, "me", data.me ?? null);
    await adoptServerShift(db, data.open_shift);
    await unblock();
    changed();
    return true;
  }

  async function delta(): Promise<void> {
    if (!win.navigator.onLine) return;
    const since = await getMeta<string>(db, "lastDeltaAt");
    if (!since) return;
    try {
      const r = await fetchJson(`/api/pos/delta${q(`&since=${encodeURIComponent(since)}`)}`);
      if (r.ok) {
        const d = r.data as PosDelta;
        await saveDelta(db, d);
        await adoptServerShift(db, d.open_shift);
        await unblock();
        changed();
      } else if (BLOCK_CODES.has(r.code)) {
        await block(r.code);
      }
    } catch {
      // offline or the server is away: the next event tries again
    }
    await counts();
  }

  async function sync(): Promise<void> {
    if (!win.navigator.onLine) return;
    set({ syncing: true });
    try {
      const out = await worker.run();
      set({ stopped: out.stopped });
      if (out.stale) set({ updateReady: true });
      if (out.stopped && BLOCK_CODES.has(out.stopped)) await block(out.stopped);
      else if (!out.busy && !out.offline && !out.stale && !out.failed && !out.stopped) await unblock();
      if (out.busy && !busyTimer) {
        busyTimer = setTimeout(() => {
          busyTimer = null;
          void sync();
        }, BUSY_RETRY_MS);
      }
      await purgeSynced(db, now().getTime());
    } finally {
      set({ syncing: false });
      await counts();
    }
  }

  async function persistStorage() {
    const s = storage === undefined ? ((win.navigator as Navigator & { storage?: StorageLike }).storage ?? null) : storage;
    if (!s?.persist) return set({ persisted: null });
    try {
      set({ persisted: (s.persisted ? await s.persisted() : false) || (await s.persist()) });
    } catch {
      set({ persisted: null });
    }
  }

  const triggers = createRefreshTriggers({ win, doc: win.document });
  const onOnline = () => {
    set({ online: true });
    void sync();
  };
  const onOffline = () => set({ online: false });
  let offTriggers: (() => void) | null = null;

  return {
    db,
    status: () => status,
    subscribe(cb: (s: TerminalStatus) => void): () => void {
      listeners.add(cb);
      return () => listeners.delete(cb);
    },

    /**
     * Opens the device: the cached data when it is this terminal's and fresh enough, else a bootstrap (needs the network). A bootstrap
     * that fails while this terminal's data is cached opens on the cache (E3-M10); an answer that blocks selling is shown on the till.
     */
    async start(): Promise<void> {
      win.removeEventListener("online", onOnline);
      win.removeEventListener("offline", onOffline);
      win.addEventListener("online", onOnline);
      win.addEventListener("offline", onOffline);
      void persistStorage();
      const term = await getMeta<PosCommon["terminal"]>(db, "terminal");
      const last = await getMeta<string>(db, "lastBootstrapAt");
      const cached = !!term && term.id === terminalId;
      const stale = !cached || !last || now().getTime() - new Date(last).getTime() > REBOOTSTRAP_MS;
      set({ blocked: (await getBlocked(db))?.code });
      if (stale) {
        if (!win.navigator.onLine) {
          set({ phase: cached ? "ready" : "needs_online" });
        } else {
          let res: true | string;
          try {
            res = await bootstrap();
          } catch {
            res = "OFFLINE";
          }
          if (res !== true) {
            if (!cached) return set(res === "OFFLINE" ? { phase: "needs_online" } : { phase: "failed", error: res });
            set({ phase: "ready" });
          }
        }
      }
      if (status.phase === "loading" || status.phase === "ready") set({ phase: "ready" });
      if (status.phase !== "ready") return;
      await counts();
      offTriggers = triggers.onRefreshTrigger(() => {
        void delta().then(sync);
      });
      if (!stale) void delta();
      void sync();
    },

    /** after a sale or a drawer document: try to upload it now */
    afterSave: () => {
      void counts().then(sync);
    },
    shiftOpened: () => triggers.shiftOpened(),
    refreshCounts: counts,
    /** a delta now (after the member set their POS PIN: the till needs the new hash) */
    refresh: async () => {
      await delta();
    },
    /** the cashier sends the parked documents again */
    async retryParked(): Promise<void> {
      if ((await unparkOutbox(db)) > 0) await sync();
      else await counts();
    },

    stop() {
      win.removeEventListener("online", onOnline);
      win.removeEventListener("offline", onOffline);
      offTriggers?.();
      offTriggers = null;
      if (busyTimer) clearTimeout(busyTimer);
      busyTimer = null;
      // the database stays open: React may start the same terminal again (Strict Mode, a remount)
    },
  };
}

export type Terminal = ReturnType<typeof createTerminal>;
