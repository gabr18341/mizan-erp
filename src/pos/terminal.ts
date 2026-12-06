// The device's link to the server (TRD 04 §3, §5): the first load (bootstrap, again after 7 days), the delta on events only (a shift
// opens, the network comes back, the page becomes visible; at most one a minute), and the upload of the outbox after every sale and
// whenever the network is back. Holds what the status bar shows: online, the documents waiting, the ones the server rejected.
import type { ActionResult } from "@/lib/actions/result";
import { createRefreshTriggers } from "./events";
import { getMeta, openPosDb, purgeSynced, saveBootstrap, saveDelta, setMeta } from "./local-repository";
import type { PosDb } from "./local-repository";
import { createSyncWorker } from "./sync-worker";
import type { PosBatch, PosBootstrap, PosCommon, PosDelta, SyncResponse } from "./types";

const REBOOTSTRAP_MS = 7 * 86_400_000;

export type TerminalStatus = {
  phase: "loading" | "ready" | "needs_online" | "failed";
  /** the error code of a failed first load (TERMINAL_NOT_ACTIVE, NOT_A_MEMBER ...) */
  error?: string;
  online: boolean;
  syncing: boolean;
  pending: number;
  rejected: number;
  /** the last upload stopped on an error no retry fixes */
  stopped?: string;
};

export type TerminalDeps = {
  companyId: string;
  terminalId: string;
  send: (batch: PosBatch) => Promise<ActionResult<SyncResponse>>;
  win?: Window;
  fetchJson?: (url: string) => Promise<ActionResult<unknown>>;
  now?: () => Date;
};

async function defaultFetch(url: string): Promise<ActionResult<unknown>> {
  const r = await fetch(url, { credentials: "same-origin", cache: "no-store" });
  return (await r.json()) as ActionResult<unknown>;
}

export function createTerminal({ companyId, terminalId, send, win = window, fetchJson = defaultFetch, now = () => new Date() }: TerminalDeps) {
  const db: PosDb = openPosDb(companyId);
  let status: TerminalStatus = { phase: "loading", online: win.navigator.onLine, syncing: false, pending: 0, rejected: 0 };
  const listeners = new Set<(s: TerminalStatus) => void>();
  const set = (patch: Partial<TerminalStatus>) => {
    status = { ...status, ...patch };
    for (const l of listeners) l(status);
  };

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
  const worker = createSyncWorker({ db, send, sleep, now });
  const q = (extra = "") => `?company=${encodeURIComponent(companyId)}&terminal=${encodeURIComponent(terminalId)}${extra}`;

  async function counts() {
    const [pending, rejected] = await Promise.all([
      db.outbox.where("status").anyOf("pending", "sending").count(),
      db.outbox.where("status").equals("rejected").count(),
    ]);
    set({ pending, rejected });
  }

  async function bootstrap(): Promise<boolean> {
    const r = await fetchJson(`/api/pos/bootstrap${q()}`);
    if (!r.ok) {
      set({ phase: "failed", error: r.code });
      return false;
    }
    const data = r.data as PosBootstrap & { me?: string };
    await saveBootstrap(db, data, now().toISOString());
    await setMeta(db, "me", data.me ?? null);
    return true;
  }

  async function delta(): Promise<void> {
    if (!win.navigator.onLine) return;
    const since = await getMeta<string>(db, "lastDeltaAt");
    if (!since) return;
    try {
      const r = await fetchJson(`/api/pos/delta${q(`&since=${encodeURIComponent(since)}`)}`);
      if (r.ok) await saveDelta(db, r.data as PosDelta);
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
      await purgeSynced(db, now().getTime());
    } finally {
      set({ syncing: false });
      await counts();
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

    /** Opens the device: the cached data when it is this terminal's and fresh enough, else a bootstrap (needs the network). */
    async start(): Promise<void> {
      win.removeEventListener("online", onOnline);
      win.removeEventListener("offline", onOffline);
      win.addEventListener("online", onOnline);
      win.addEventListener("offline", onOffline);
      const term = await getMeta<PosCommon["terminal"]>(db, "terminal");
      const last = await getMeta<string>(db, "lastBootstrapAt");
      const stale = !term || term.id !== terminalId || !last || now().getTime() - new Date(last).getTime() > REBOOTSTRAP_MS;
      if (stale) {
        if (!win.navigator.onLine) {
          set({ phase: term && term.id === terminalId ? "ready" : "needs_online" });
        } else {
          try {
            if (!(await bootstrap())) return;
          } catch {
            set({ phase: term && term.id === terminalId ? "ready" : "needs_online" });
            if (!(term && term.id === terminalId)) return;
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

    stop() {
      win.removeEventListener("online", onOnline);
      win.removeEventListener("offline", onOffline);
      offTriggers?.();
      offTriggers = null;
      // the database stays open: React may start the same terminal again (Strict Mode, a remount)
    },
  };
}

export type Terminal = ReturnType<typeof createTerminal>;
