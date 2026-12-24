// The device's link to the server (TRD 04 §3, §5): the first load (bootstrap, again after 7 days), the delta on events only (a shift
// opens, the network comes back, the page becomes visible; at most one a minute), and the upload of the outbox after every sale and
// whenever the network is back (one upload at a time across tabs). Holds what the status bar shows: online, the documents waiting,
// the ones the server rejected or holds for review, a device that must stop selling (blocked), and an update of the app that is ready.
import type { ActionResult } from "@/lib/actions/result";
import { createRefreshTriggers } from "./events";
import {
  adoptServerShift,
  claimTerminal,
  clearBlocked,
  docOwner,
  foreignQueue,
  heldBehind,
  parkedMovements,
  getBlocked,
  getMeta,
  openPosDb,
  purgeSynced,
  reconcileOpenShift,
  releaseHeldRejects,
  saveBootstrap,
  saveDelta,
  setBlocked,
  setSignedIn,
  signedInMember,
} from "./local-repository";
import type { PosDb } from "./local-repository";
import { BLOCK_CODES, STUCK_AFTER_ATTEMPTS, WIPE_CODES } from "./protocol";
import type { StuckCode, SyncBatch, SyncResponse } from "./protocol";
import { rememberTillSession, TILL_SESSION_KEY, tillSessionIs } from "@/lib/pos/till-session";
import { createSyncLock } from "./sync-lock";
import type { SyncLock } from "./sync-lock";
import { createSyncWorker } from "./sync-worker";
import { createThumbs } from "./item-thumbs";
import type { FetchThumbs, ThumbStore } from "./item-thumbs";
import { syncLogo } from "./logo-cache";
import type { PosBootstrap, PosCommon, PosDelta } from "./types";

const REBOOTSTRAP_MS = 7 * 86_400_000;
/** no more item pictures once the browser says this share of the site's storage is used (T009) */
const STORAGE_SHARE = 0.8;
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
  /**
   * T005 task 2: blocked = SUBSCRIPTION_READ_ONLY for SOME documents only: the sales made inside the write window were uploaded, the later
   * ones wait in the queue (they upload after a renewal). Absent = the full block (the whole request was refused).
   */
  readOnlyPartial?: boolean;
  /** the upload queue stands still behind its head document (protocol STUCK_CODES); number = an invoice's number */
  stuck?: { code: StuckCode; number?: string };
  /**
   * the device's database belongs to another terminal of the company that still has documents to upload (error TERMINAL_SWITCH_PENDING):
   * that terminal and how many; nothing is uploaded or sold here until they are sent from that terminal's address (nav round N3)
   */
  switchRefused?: { terminal: { id: string; code: string | null; name: string | null }; unsent: number };
  /** this page took the device over from another terminal with nothing left to upload (review N3 m-7): what that cleared */
  switched?: { from: { id: string; code: string | null; name: string | null }; heldCleared: number; shiftOpen: boolean };
  /** a new version of the app is on the server (a stale server action): reload when the till is idle */
  updateReady?: boolean;
  /** navigator.storage.persist(): false = the browser may evict the device's data (the cashier is told) */
  persisted?: boolean | null;
  /** O41: the member signed in on the device (the only one who may sell here); null = not known yet */
  me?: string | null;
  /**
   * Whether `me` may be trusted (nav N4b round 1, ruling D3): confirmed = the server named the account in this page load (bootstrap / delta);
   * cached = offline, and the browser's marker says the cached account's session is still the one here (lib/pos/till-session); unconfirmed
   * = neither: nothing is unlocked, sold or uploaded until the server confirms (online).
   */
  identity: "confirmed" | "cached" | "unconfirmed";
  /** documents still to upload: pending / sending, plus a refused shift open or close that holds the queue (it is not on the server) */
  unsent: number;
  /** a refused shift open or close holds the queue (nothing newer uploads until the back office resolves it): the hand-over cannot end */
  held?: { kind: "shift" | "shift_close"; owner: string | null };
  /** carts parked on the device (cleared at the hand-over: ruling D4) */
  heldCarts: number;
  /** a shift is open on the device (whoever's) */
  shiftOpen: boolean;
  /** another member's drawer movements parked on the device (round 2, I-N1): they wait for their own cashier and block nobody */
  parked: { owner: string | null; kind: "in" | "out"; amount: string }[];
  /** O41: unsent documents of another member (owner null = unknown): nothing is sold or uploaded by this session until they go */
  foreign?: { owner: string | null; count: number };
  /** O41: the shift open on the device is another member's: only they close it here, or a supervisor online */
  foreignShift?: { owner: string; openedAt: string };
  /** O41: the server closed this device's shift (a supervisor's online close) or discarded its open: learned from bootstrap / delta */
  shiftClosedRemotely?: { closedAt: string };
  /** bumped whenever the reference data changed (bootstrap, delta, a block): the screens read it again */
  dataVersion: number;
};

type StorageLike = { persist?: () => Promise<boolean>; persisted?: () => Promise<boolean> };

export type TerminalDeps = {
  companyId: string;
  terminalId: string;
  /** uploaderUserId: the account the request is meant for (O41: the action refuses it under another session) */
  send: (batch: SyncBatch, uploaderUserId?: string) => Promise<ActionResult<SyncResponse>>;
  win?: Window;
  fetchJson?: (url: string) => Promise<ActionResult<unknown>>;
  now?: () => Date;
  /** navigator.locks (null = the IndexedDB lease) */
  locks?: Parameters<typeof createSyncLock>[0]["locks"];
  storage?: StorageLike | null;
  /** the browser's localStorage, holding the offline-trust marker (lib/pos/till-session); null = none (tests) */
  session?: Pick<Storage, "getItem" | "setItem" | "removeItem"> | null;
  /**
   * Downloads the company logo (bucket company-logos, with the member's session) for offline printing (Task 6, logo-cache.ts). Called after a
   * bootstrap and after each delta; never blocks them. Absent = the logo is not kept (tests).
   */
  fetchLogo?: ((path: string) => Promise<Blob>) | null;
  /** T009: downloads the items' small pictures (item-thumbs.ts), in the background after a bootstrap and each delta. Absent = none are kept. */
  fetchThumbs?: FetchThumbs | null;
};

async function defaultFetch(url: string): Promise<ActionResult<unknown>> {
  const r = await fetch(url, { credentials: "same-origin", cache: "no-store" });
  return (await r.json()) as ActionResult<unknown>;
}

export function createTerminal({ companyId, terminalId, send, win = window, fetchJson = defaultFetch, now = () => new Date(), locks, storage, session, fetchLogo, fetchThumbs }: TerminalDeps) {
  const marker = session === undefined ? (() => { try { return win.localStorage ?? null; } catch { return null; } })() : session;
  const db: PosDb = openPosDb(companyId);
  let status: TerminalStatus = {
    phase: "loading", online: win.navigator.onLine, syncing: false, pending: 0, rejected: 0, review: 0, dataVersion: 0, identity: "unconfirmed", unsent: 0, heldCarts: 0, shiftOpen: false, parked: [],
  };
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
  /** this page is the database's terminal (claimTerminal): false before the claim, after a refused one, or after another tab took it */
  let owned = false;
  const lost = () => {
    owned = false;
    set({ phase: "failed", error: "TERMINAL_SWITCHED" });
  };
  /** the database's record, read again (a delta, before it writes) */
  async function stillOwned(): Promise<boolean> {
    if (owned && (await getMeta<string>(db, "owner")) !== terminalId) lost();
    return owned;
  }
  // another tab that opens the device as another terminal says so at once: this page stops before its next upload reads the queue
  const ownerChannel = typeof BroadcastChannel === "undefined" ? null : new BroadcastChannel(`mizan-pos-owner:${companyId}`);
  if (ownerChannel) {
    ownerChannel.onmessage = (e: MessageEvent<{ terminalId?: unknown }>) => {
      if (owned && e.data?.terminalId !== terminalId) lost();
    };
    (ownerChannel as { unref?: () => void }).unref?.(); // Node (tests): never keeps the process alive
  }
  const SWITCHED = new Error("TERMINAL_SWITCHED");
  const baseLock = createSyncLock({ db, name: `mizan-pos-sync-${companyId}`, locks, now: () => now().getTime() });
  // the worker renews the lock before it reads the queue and before every request: there it also checks that this page is still the
  // database's terminal, so it never reads (and sends under its own id) the documents of a terminal another tab switched to
  const lock: SyncLock = (fn) => baseLock((renew) => fn(async () => {
    await renew();
    if (!owned) throw SWITCHED;
  }));
  // O41: the account signed in on the device, as the device last heard it from the server (bootstrap / delta `me`)
  const uploader = async () => {
    const userId = await getMeta<string | null>(db, "me");
    return userId ? { userId, memberId: await signedInMember(db) } : null;
  };
  const worker = createSyncWorker({ db, send, uploader, sleep, now, lock, isOnline: () => win.navigator.onLine });
  /** one identity refresh per UPLOADER_CHANGED streak (never a loop of deltas) */
  let identityRetried = false;
  const q = (extra = "") => `?company=${encodeURIComponent(companyId)}&terminal=${encodeURIComponent(terminalId)}${extra}`;
  let busyTimer: ReturnType<typeof setTimeout> | null = null;

  async function counts() {
    const [pending, rejected, review, me, open] = await Promise.all([
      db.outbox.where("status").anyOf("pending", "sending").count(),
      db.outbox.where("status").equals("rejected").count(),
      db.outbox.where("status").equals("synced").filter((r) => (r.reviewCodes?.length ?? 0) > 0).count(),
      signedInMember(db),
      db.shifts.where("status").equals("open").first(),
    ]);
    const f = await foreignQueue(db, me);
    const heldRow = await heldBehind(db);
    const heldRows = await db.outbox.where("status").equals("rejected").filter((r) => r.kind === "shift" || r.kind === "shift_close").count();
    const heldCarts = await db.held.count();
    const parked = await parkedMovements(db, me);
    set({
      // the parked movements are not this member's to upload: they count for nobody's hand-over but their cashier's
      pending, rejected, review, me, unsent: pending - parked.length + heldRows, heldCarts, parked: parked.map(({ owner, kind, amount }) => ({ owner, kind, amount })), shiftOpen: !!open,
      held: heldRow ? { kind: heldRow.kind as "shift" | "shift_close", owner: await docOwner(db, heldRow) } : undefined,
      foreign: f ? { owner: f.owner, count: f.count } : undefined,
      foreignShift: open && open.cashier_member_id !== me ? { owner: open.cashier_member_id, openedAt: open.opened_at } : undefined,
    });
  }

  /** the server named the account signed in (this page load): it is trusted, and remembered for an offline reload (D3) */
  function confirm(userId: string | null) {
    if (!userId) return;
    rememberTillSession(marker, userId);
    trustedUser = userId;
    set({ identity: "confirmed" });
  }

  /** the account the till trusts now (confirmed or vouched by the marker); another tab's change of the marker withdraws it (round 2) */
  let trustedUser: string | null = null;
  const onStorage = (e: Event) => {
    const { key, newValue } = e as StorageEvent;
    if (key !== TILL_SESSION_KEY && key !== null) return;
    if (status.identity === "unconfirmed" || newValue === trustedUser) return;
    // another tab signed out (removed) or signed in as another account (changed): lock at once, online and offline
    trustedUser = null;
    set({ identity: "unconfirmed" });
    if (win.navigator.onLine) void delta(); // online: the server names the account now signed in
  };

  /** offline start: the cached account is trusted only while the browser's marker says its session is the one here (D3) */
  async function trustCache() {
    if (status.identity === "confirmed") return;
    const userId = await getMeta<string | null>(db, "me");
    const ok = tillSessionIs(marker, userId);
    trustedUser = ok ? userId ?? null : null;
    set({ identity: ok ? "cached" : "unconfirmed" });
  }

  /** the server's open shift against the device's (O41 item 3): a shift closed online is closed here too, and the till says so */
  async function learnShift(open: PosCommon["open_shift"], serverTime: string) {
    const closed = await reconcileOpenShift(db, open, serverTime);
    if (closed) set({ shiftClosedRemotely: { closedAt: serverTime } });
    await adoptServerShift(db, open);
  }

  /** a server answer that stops selling (BLOCK_CODES); the revoked terminal / removed member also forgets members and customers */
  async function block(code: string, partial = false) {
    await setBlocked(db, code, now().toISOString(), WIPE_CODES.has(code), partial);
    set({ blocked: code, readOnlyPartial: partial || undefined });
    if (WIPE_CODES.has(code)) void thumbs?.clear(); // after the block is set: a round still running writes nothing more
    changed();
  }

  /**
   * A POSITIVE answer of the server lifts the block (round 1, I-1): a bootstrap or delta answered ok proves the terminal, the member,
   * the branch and the session are valid again (they authorize pos.use at the terminal's branch), but they are reads, allowed on a
   * read-only subscription: only a WRITE answered ok (a sync request, possibly the empty probe) lifts SUBSCRIPTION_READ_ONLY. A run that
   * sent nothing, or failed, lifts nothing.
   */
  async function unblock(via: "read" | "write" | "bootstrap") {
    const b = await getBlocked(db);
    if (!b) return;
    if (via !== "write" && b.code === "SUBSCRIPTION_READ_ONLY") return;
    // the block had wiped the members and the customers (WIPE_CODES): a delta brings back only what changed since, so the customers
    // would stay empty until the next weekly bootstrap. Load everything again FIRST and lift the block only when that succeeded (the
    // bootstrap lifts it itself, via "bootstrap"); a failed one (network, server) leaves the block and the wipe mark in place, so the
    // next contact retries it, and never escapes as a rejection (final wave S2 / W6 N1)
    if (via !== "bootstrap" && WIPE_CODES.has(b.code)) {
      try {
        await bootstrap();
      } catch {
        // offline or the server is away: stay blocked, the next contact tries again
      }
      return;
    }
    await clearBlocked(db);
    set({ blocked: undefined, readOnlyPartial: undefined });
    changed();
  }

  /** after an upload that could not tell why it failed: is the session still there? (an expired one is sent to /login by the proxy) */
  async function sessionGone(): Promise<boolean> {
    try {
      const r = await fetchJson("/api/pos/session");
      return !r.ok && r.code === "NOT_AUTHENTICATED";
    } catch {
      return false;
    }
  }

  /** Task 6: the logo follows company.logo_path (unchanged = nothing; null = removed; a failed download keeps the last one). Not awaited. */
  let logoRun: Promise<void> = Promise.resolve();
  function refreshLogo(company: { logo_path?: string | null } | null | undefined) {
    if (!fetchLogo) return;
    const path = company?.logo_path ?? null;
    logoRun = logoRun.then(() => syncLogo(db, path, fetchLogo));
  }

  /** T009: the items' small pictures. Never awaited by a start, a delta, an upload or a sale; not on a connection that saves data. */
  let stopped = false;
  type NavigatorExtra = Navigator & { connection?: { saveData?: boolean }; storage?: { estimate?: () => Promise<{ usage?: number; quota?: number }> } };
  const nav = win.navigator as NavigatorExtra;
  const thumbs = fetchThumbs ? createThumbs({
    companyId, db, fetchThumbs,
    mayLoad: () => (stopped || !win.navigator.onLine || !owned || !!status.blocked || nav.connection?.saveData ? "no" : status.syncing ? "later" : "now"),
    roomLeft: async () => {
      const e = await nav.storage?.estimate?.().catch(() => undefined);
      return !e?.quota || (e.usage ?? 0) / e.quota < STORAGE_SHARE;
    },
  }) : null;

  /** true = saved; else the error code */
  async function bootstrap(): Promise<true | string> {
    const r = await fetchJson(`/api/pos/bootstrap${q()}`);
    if (!r.ok) {
      if (BLOCK_CODES.has(r.code)) await block(r.code);
      return r.code;
    }
    const data = r.data as PosBootstrap & { me?: string };
    await saveBootstrap(db, data, now().toISOString());
    refreshLogo(data.company);
    await setSignedIn(db, data.me ?? null);
    confirm(data.me ?? null);
    await learnShift(data.open_shift, data.server_time);
    await unblock("bootstrap");
    changed();
    void thumbs?.refresh();
    return true;
  }

  async function delta(): Promise<void> {
    if (!win.navigator.onLine || !(await stillOwned())) return;
    const since = await getMeta<string>(db, "lastDeltaAt");
    if (!since) return;
    try {
      const r = await fetchJson(`/api/pos/delta${q(`&since=${encodeURIComponent(since)}`)}`);
      if (r.ok) {
        const d = r.data as PosDelta & { me?: string };
        await saveDelta(db, d);
        refreshLogo(d.company);
        // the account signed in on the device may have changed since the bootstrap (round 1, m4)
        if (d.me) await setSignedIn(db, d.me);
        confirm(d.me ?? null);
        await learnShift(d.open_shift, d.server_time);
        await unblock("read");
        changed();
        void thumbs?.refresh();
      } else if (BLOCK_CODES.has(r.code)) {
        await block(r.code);
      } else {
        await trustCache(); // no answer about the account (the server failed): as offline (D3)
      }
    } catch {
      // offline or the server is away: the next event tries again; meanwhile the cache is trusted only as offline (D3)
      await trustCache();
    }
    await counts();
  }


  async function sync(opts: { allowForeign?: boolean } = {}): Promise<void> {
    if (await syncRun(opts)) await syncRun(opts);
  }

  /** the last upload run's summary (a supervisor's upload for review reports it as it was: D5) */
  let lastRun: Awaited<ReturnType<typeof worker.run>> | null = null;

  /** one upload run; true = the device learned who is signed in now (UPLOADER_CHANGED) and should upload again */
  async function syncRun(opts: { allowForeign?: boolean }): Promise<boolean | void> {
    if (!win.navigator.onLine) return;
    // D3 / C1: never a request under an account the server has not confirmed in this page load: ask first (the delta names it)
    if (status.identity !== "confirmed") await delta();
    if (status.identity !== "confirmed") return;
    set({ syncing: true });
    let again = false;
    try {
      let out: Awaited<ReturnType<typeof worker.run>>;
      try {
        out = await worker.run(opts);
        lastRun = out;
      } catch (e) {
        if (e === SWITCHED) return; // said by stillOwned; nothing was read or sent
        throw e;
      }
      set({ stopped: out.stopped });
      // O41: this browser's session is another account than the device knew: learn who is signed in (delta `me`), then upload what is
      // that member's. Once per streak: a second refusal waits for the next event
      if (out.identityChanged) {
        set({ identity: "unconfirmed" });
        if (!identityRetried) {
          identityRetried = true;
          await delta();
          again = true;
        }
        return again;
      }
      if (out.contacted) identityRetried = false;
      // a stale action or a refused request may be an ended session the proxy redirected to /login: then say "sign in again"
      // a block raised by THIS run stands until a later positive answer: an earlier request of the same run answered ok must not lift
      // it (fix wave 6 round 1, w3 re-review new minor 2)
      let raised = false;
      if ((out.stale || out.stuck === "TRANSPORT" || out.stuck === "ENVELOPE") && (await sessionGone())) {
        await block("NOT_AUTHENTICATED");
        raised = true;
      } else if (out.stale) {
        set({ updateReady: true });
      }
      // T005 task 2: SUBSCRIPTION_READ_ONLY answered per document (the earlier sales went up, the later ones are held) is a partial block;
      // so is an upload the server took whole while saying read_only (fix round 1, m1): it never lifts the block
      if (out.stopped && BLOCK_CODES.has(out.stopped)) await block(out.stopped, out.stopped === "SUBSCRIPTION_READ_ONLY" && !!out.readOnly);
      else if (raised) {
        // nothing lifts it in this run
      } else if (out.readOnly) await block("SUBSCRIPTION_READ_ONLY", true);
      else if (out.contacted) await unblock("write");
      else if (status.blocked && !out.busy && !out.offline && !out.stale && !out.stuck && !out.stopped) {
        // blocked with nothing to upload: an empty request asks the server whether the condition is gone (a positive answer only)
        try {
          const who = await uploader();
          const r = await (who ? send({ docs: [] }, who.userId) : send({ docs: [] }));
          if (r.ok) await unblock("write");
          // the empty probe is refused whole after the window: a partial block stays partial (the earlier sales did go up)
          else if (BLOCK_CODES.has(r.code)) await block(r.code, r.code === "SUBSCRIPTION_READ_ONLY" && !!status.readOnlyPartial);
        } catch {
          // offline or the server is away: stay blocked
        }
      }
      if (!out.busy && !out.offline && !out.stale) await showStuck(out);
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

  /** what the cashier sees about a queue that stands still: at once for a stop that needs someone, after a few tries for a transient one */
  async function showStuck(out: { stuck?: StuckCode; stuckKey?: string; stuckAttempts?: number }) {
    if (!out.stuck || !out.stuckKey) return set({ stuck: undefined });
    const transient = out.stuck === "TIMEOUT" || out.stuck === "TRANSPORT" || out.stuck === "UNKNOWN" || out.stuck === "NO_RESULT";
    if (transient && (out.stuckAttempts ?? 0) < STUCK_AFTER_ATTEMPTS) return;
    const row = await db.outbox.get(out.stuckKey);
    const number = row?.kind === "invoice" ? (row.doc as { number?: string }).number : undefined;
    set({ stuck: { code: out.stuck, ...(number ? { number } : {}) } });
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
    void sync(); // asks the server who is signed in first when it has not confirmed it yet (syncRun)
  };
  const onOffline = () => {
    set({ online: false });
    void trustCache(); // an account the server had not confirmed yet is trusted offline only through the marker (D3)
  };
  let offTriggers: (() => void) | null = null;

  return {
    db,
    /** T009: the pictures the device keeps; null = none are kept */
    thumbs: thumbs as ThumbStore | null,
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
      // the database belongs to one terminal at a time: another terminal's unsent documents are never uploaded under this one
      const claim = await claimTerminal(db, terminalId);
      if (!claim.ok) return set({ phase: "failed", error: "TERMINAL_SWITCH_PENDING", switchRefused: { terminal: claim.owner, unsent: claim.unsent } });
      owned = true;
      stopped = false;
      // fix round 1 (I1): documents a first-T005 till marked rejected for SUBSCRIPTION_READ_ONLY (held, never an issue) go back in the queue
      await releaseHeldRejects(db);
      if (claim.reset) {
        ownerChannel?.postMessage({ terminalId });
        set({ switched: { from: claim.from, heldCleared: claim.heldCleared, shiftOpen: claim.shiftOpen } });
        changed();
      }
      win.removeEventListener("online", onOnline);
      win.removeEventListener("offline", onOffline);
      win.removeEventListener("storage", onStorage);
      win.addEventListener("online", onOnline);
      win.addEventListener("offline", onOffline);
      win.addEventListener("storage", onStorage);
      void persistStorage();
      const term = await getMeta<PosCommon["terminal"]>(db, "terminal");
      const last = await getMeta<string>(db, "lastBootstrapAt");
      const cached = !!term && term.id === terminalId;
      const stale = !cached || !last || now().getTime() - new Date(last).getTime() > REBOOTSTRAP_MS;
      const b = await getBlocked(db);
      set({ blocked: b?.code, readOnlyPartial: b?.partial || undefined });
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
            if (!BLOCK_CODES.has(res)) await trustCache(); // the server did not answer about the account: as offline (D3)
            set({ phase: "ready" });
          }
        }
      }
      if (status.phase === "loading" || status.phase === "ready") set({ phase: "ready" });
      if (status.phase !== "ready") return;
      await counts();
      offTriggers = triggers.onRefreshTrigger(() => {
        void delta().then(() => sync());
      });
      if (!win.navigator.onLine) await trustCache();
      // the first upload only after the start-up contact confirmed the account (C1: never `delta` and `sync` racing on the cached `me`)
      void (async () => {
        if (!stale) await delta();
        await sync();
      })();
    },

    /** after a sale or a drawer document: try to upload it now */
    afterSave: () => {
      void counts().then(() => sync());
    },
    shiftOpened: () => triggers.shiftOpened(),
    refreshCounts: counts,
    /** a delta now (after the member set their POS PIN: the till needs the new hash) */
    refresh: async () => {
      await delta();
    },
    /** the cashier asks for an upload now (the stuck-queue message's "try again", the hand-over's upload step) */
    retry: () => sync(),
    /**
     * O41: a supervisor (pos.sync.resolve; the screen offers it only to them) uploads another member's documents on purpose: the server
     * refuses them (CASHIER_NOT_UPLOADER) and they land on «مراجعة نقطة البيع», where they are discarded with a reason and any money
     * taken is entered as a back-office sale. Nothing is posted under the other member's name.
     */
    uploadForeign: async () => {
      lastRun = null;
      if (!win.navigator.onLine) return { offline: true } as const;
      await sync({ allowForeign: true });
      return lastRun ?? ({ notConfirmed: true } as const);
    },
    /** the till has shown that the server closed its shift */
    dismissShiftClosed: () => set({ shiftClosedRemotely: undefined }),

    stop() {
      stopped = true;
      thumbs?.stop();
      win.removeEventListener("online", onOnline);
      win.removeEventListener("offline", onOffline);
      win.removeEventListener("storage", onStorage);
      offTriggers?.();
      offTriggers = null;
      if (busyTimer) clearTimeout(busyTimer);
      busyTimer = null;
      // the database stays open: React may start the same terminal again (Strict Mode, a remount)
    },
  };
}

export type Terminal = ReturnType<typeof createTerminal>;
