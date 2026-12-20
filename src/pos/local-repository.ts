// The device database (TRD 04 §2): one IndexedDB "mizan-pos-<companyId>" per company, through Dexie. Reference data comes
// from pos_bootstrap / pos_delta; the outbox holds the documents until the server answers posted / duplicate.
// Amounts are stored as decimal strings. The invoice counter and the invoice are written in ONE transaction, so a failed
// save never consumes a number and a saved invoice always has its number (no gap, no duplicate).
import Dexie from "dexie";
import type { Table } from "dexie";
import Decimal from "decimal.js";
import type {
  Dec,
  HeldCart,
  LocalBarcode,
  LocalCustomer,
  LocalItem,
  LocalPrice,
  LocalShift,
  LocalUser,
  OutboxEntry,
  OutboxKind,
  PosBootstrap,
  PosCommon,
  PosDelta,
  PosCashMovementDoc,
  PosShiftDoc,
  ServerCustomer,
  ServerItem,
} from "./types";
import { isSynced, reviewCodesOf } from "./protocol";
import type { SyncResult } from "./protocol";

export const SCHEMA_VERSION = 1;

type Meta = { key: string; value: unknown };
type Rate = { currency: string; rate: Dec | null; effective_at: string };
type StockRow = { key: string; item_id: string; batch_id: string | null; batch_no: string | null; expiry_date: string | null; qty: Dec };
type Setting = { key: string; value: unknown };
type QuickButton = { position: number; id: string; item_id: string; item_unit_id: string | null; label: string | null };
type Tax = { id: string; name_ar: string; rate: Dec; is_inclusive: boolean; is_active: boolean };
export type OutboxRow = OutboxEntry & { seq: number };

export class PosDb extends Dexie {
  meta!: Table<Meta, string>;
  items!: Table<LocalItem, string>;
  barcodes!: Table<LocalBarcode, string>;
  prices!: Table<LocalPrice, [string, string]>;
  rates!: Table<Rate, string>;
  stock!: Table<StockRow, string>;
  customers!: Table<LocalCustomer, string>;
  users!: Table<LocalUser, string>;
  taxes!: Table<Tax, string>;
  quickButtons!: Table<QuickButton, number>;
  settings!: Table<Setting, string>;
  outbox!: Table<OutboxRow, string>;
  shifts!: Table<LocalShift, string>;
  held!: Table<HeldCart, string>;

  constructor(name: string) {
    super(name);
    this.version(SCHEMA_VERSION).stores({
      meta: "key",
      items: "id, code, scale_code",
      barcodes: "barcode, item_id",
      prices: "[item_unit_id+price_list_id], item_id",
      rates: "currency",
      stock: "key, item_id",
      customers: "id",
      users: "member_id",
      taxes: "id",
      quickButtons: "position",
      settings: "key",
      outbox: "key, seq, status, kind, customerId",
      shifts: "client_uuid, status",
      held: "id",
    });
  }
}

export function openPosDb(companyId: string): PosDb {
  return new PosDb(`mizan-pos-${companyId}`);
}

const dec = (v: number | string | null | undefined): Dec | null => (v === null || v === undefined ? null : new Decimal(v).toString());

export async function getMeta<T>(db: PosDb, key: string): Promise<T | undefined> {
  return (await db.meta.get(key))?.value as T | undefined;
}

export async function setMeta(db: PosDb, key: string, value: unknown): Promise<void> {
  await db.meta.put({ key, value });
}

// ---------------------------------------------------------------- reference data
function splitItem(it: ServerItem): { item: LocalItem; barcodes: LocalBarcode[]; prices: LocalPrice[] } {
  const { units, ...rest } = it;
  return {
    item: { ...rest, units: units.map((u) => ({ id: u.id, unit_id: u.unit_id, factor: new Decimal(u.factor).toString() })) },
    barcodes: units.flatMap((u) => u.barcodes.map((barcode) => ({ barcode, item_id: it.id, item_unit_id: u.id }))),
    prices: units.flatMap((u) =>
      u.prices.map((p) => ({ item_unit_id: u.id, price_list_id: p.price_list_id, item_id: it.id, price: new Decimal(p.price).toString() })),
    ),
  };
}

/**
 * The server's clock when a bootstrap / delta answer was computed: their server_time lags the clock by one minute on purpose
 * (pos_bootstrap / pos_delta: "clock_timestamp() - interval '1 minute'", so p_since never misses a late commit). A customer's
 * balance is taken at the real clock, so its snapshot time is server_time + 1 minute (E3-I5).
 */
export const snapshotTime = (serverTime: string): string => new Date(new Date(serverTime).getTime() + 60_000).toISOString();

// M5: keys a device never keeps, whatever a server sends (the national ID, the e-mail and the contact person stay on the server)
const NOT_KEPT = ["national_id", "email", "contact_name"] as const;

const localCustomer = (c: ServerCustomer, at: string): LocalCustomer => {
  const kept = { ...c } as ServerCustomer & Partial<Record<(typeof NOT_KEPT)[number], unknown>>;
  for (const k of NOT_KEPT) delete kept[k];
  return {
    ...kept,
    credit_limit: dec(c.credit_limit),
    balance: new Decimal(c.balance).toString(),
    snapshot_at: at,
  };
};

/**
 * M5: a cached customer's type, tax number and commercial registration as a receipt would print them. An absent key (an older server, or a
 * customer cached before M5 and unchanged since: pos_delta sends a customer when he changes) reads as unknown: type null, numbers null.
 */
export function customerLegal(c: Pick<ServerCustomer, "customer_type" | "tax_number" | "commercial_registration"> | null | undefined): {
  type: "individual" | "company" | null; taxNumber: string | null; commercialRegistration: string | null;
} {
  const text = (v: unknown) => (typeof v === "string" && v.trim() !== "" ? v : null);
  return {
    type: c?.customer_type === "individual" || c?.customer_type === "company" ? c.customer_type : null,
    taxNumber: text(c?.tax_number),
    commercialRegistration: text(c?.commercial_registration),
  };
}

async function putCommon(db: PosDb, c: PosCommon): Promise<void> {
  await db.meta.bulkPut([
    { key: "schemaVersion", value: SCHEMA_VERSION },
    { key: "terminal", value: c.terminal },
    { key: "company", value: c.company },
    { key: "branch", value: c.branch },
    { key: "warehouse", value: c.warehouse },
    { key: "cashAccountId", value: c.cash_account_id },
    { key: "subscriptionEndsAt", value: c.subscription_ends_at },
    { key: "priceLists", value: c.price_lists },
    { key: "units", value: c.units },
    { key: "cashCounters", value: c.cash_counters ?? [] },
    // null = the server sent none (an older server): the till shows no category chips
    { key: "categories", value: c.categories ?? null },
    { key: "lastDeltaAt", value: c.server_time },
  ]);
  await db.rates.put({ currency: "USD", rate: dec(c.rates.USD), effective_at: c.server_time });
  await db.taxes.clear();
  await db.taxes.bulkPut(c.taxes.map((t) => ({ ...t, rate: new Decimal(t.rate).toString() })));
  await db.users.clear();
  await db.users.bulkPut(c.users);
  await db.quickButtons.clear();
  await db.quickButtons.bulkPut(c.quick_buttons.map((q) => ({ ...q })));
  await db.settings.clear();
  await db.settings.bulkPut(Object.entries({ ...c.company.settings, branch: c.branch.settings }).map(([key, value]) => ({ key, value })));
}

async function replaceItems(db: PosDb, items: ServerItem[]): Promise<void> {
  const ids = items.map((i) => i.id);
  await db.barcodes.where("item_id").anyOf(ids).delete();
  await db.prices.where("item_id").anyOf(ids).delete();
  const parts = items.map(splitItem);
  await db.items.bulkPut(parts.map((p) => p.item));
  await db.barcodes.bulkPut(parts.flatMap((p) => p.barcodes));
  await db.prices.bulkPut(parts.flatMap((p) => p.prices));
}

/** meta key: a new random stamp each time the device's items change (a bootstrap, or a delta that carried items); read by the till (review M1) */
export const ITEMS_AT = "itemsAt";

const CATALOG = (db: PosDb) => [db.meta, db.items, db.barcodes, db.prices, db.rates, db.stock, db.customers, db.users, db.taxes, db.quickButtons, db.settings];

/** Replaces every reference store with a pos_bootstrap answer (the outbox, shifts and held carts are kept). */
export async function saveBootstrap(db: PosDb, b: PosBootstrap, nowIso: string): Promise<void> {
  await db.transaction("rw", CATALOG(db), async () => {
    await Promise.all([db.items.clear(), db.barcodes.clear(), db.prices.clear(), db.stock.clear(), db.customers.clear()]);
    await putCommon(db, b);
    await replaceItems(db, b.items);
    await db.meta.put({ key: ITEMS_AT, value: crypto.randomUUID() });
    await db.stock.bulkPut(
      b.stock.flatMap((s): StockRow[] =>
        s.batches.length === 0
          ? [{ key: `${s.item_id}|`, item_id: s.item_id, batch_id: null, batch_no: null, expiry_date: null, qty: new Decimal(s.qty).toString() }]
          : s.batches.map((bt) => ({
              key: `${s.item_id}|${bt.batch_id}`, item_id: s.item_id, batch_id: bt.batch_id, batch_no: bt.batch_no,
              expiry_date: bt.expiry_date, qty: new Decimal(bt.qty).toString(),
            })),
      ),
    );
    await db.customers.bulkPut(b.customers.map((c) => localCustomer(c, snapshotTime(b.server_time))));
    await setMeta(db, "lastBootstrapAt", nowIso);
  });
}

/** Applies a pos_delta answer: changed items and customers, the common part in full, and the issues the server closed. */
export async function saveDelta(db: PosDb, d: PosDelta): Promise<void> {
  await db.transaction("rw", [...CATALOG(db), db.outbox], async () => {
    await putCommon(db, d);
    await replaceItems(db, d.items);
    // the till reads the whole catalogue again only when it changed (review M1): a delta with no item kept the stamp
    if (d.items.length > 0 || d.deleted_items.length > 0) await db.meta.put({ key: ITEMS_AT, value: crypto.randomUUID() });
    if (d.deleted_items.length > 0) {
      await db.items.bulkDelete(d.deleted_items);
      await db.barcodes.where("item_id").anyOf(d.deleted_items).delete();
      await db.prices.where("item_id").anyOf(d.deleted_items).delete();
    }
    // a customer the delta carries comes with its CURRENT balance, which already includes every invoice the server posted: its
    // snapshot time moves with it, so the device's synced credit invoices are not counted a second time (E3-I5)
    for (const c of d.customers) {
      await db.customers.put(localCustomer(c, snapshotTime(d.server_time)));
    }
    // the issues the back office closed since: a refused document resolved (retried: it is on the server now) or discarded; a review
    // closed (resolved, discarded, or 'attached' when its shift arrived) no longer needs following up on the device (round 1, m6/m8).
    // A shift close's issue carries the SHIFT's uuid: its outbox row is close:<uuid>, not the shift open's row.
    for (const i of d.issues) {
      const key = i.doc_type === "shift_close" ? `close:${i.client_uuid}` : i.client_uuid;
      const row = await db.outbox.get(key);
      if (!row || i.status === "open") continue;
      if (i.kind === "review") {
        // fix wave 6 round 1: an accepted review shows as reviewed (resolution 'reviewed'); 'attached' when its shift arrived. An older
        // server sends no resolution: a closed review was then always an acknowledgement, so it shows as reviewed too
        const outcome = i.resolution === "attached" ? "attached" : "reviewed";
        if (row.issueId === i.issue_id || row.status === "synced") await db.outbox.update(key, { reviewCodes: undefined, issueId: undefined, reviewOutcome: outcome });
        continue;
      }
      if (row.status !== "rejected" && row.status !== "pending") continue;
      // a refused close replaced by the cashier's own close of that shift (N6 rule F): it never posted and leaves the queue as such
      if (i.resolution === "superseded") {
        await db.outbox.update(key, { status: "discarded", superseded: true, issueId: undefined });
        continue;
      }
      // a retried document is on the server; a review its retry opened is followed up by the resolver, not by the till. The resolution
      // decides when the server sends it; without it, the status does (an older server)
      const retried = i.resolution === "retry" ? true : i.resolution === "discard" ? false : i.status === "resolved";
      await db.outbox.update(key, retried
        ? { status: "synced", serverId: i.invoice_id ?? row.serverId, syncedAt: d.server_time, lastError: undefined, issueId: undefined, reviewCodes: undefined }
        : { status: "discarded" });
    }
  });
}

// ---------------------------------------------------------------- the outbox
async function nextSeq(db: PosDb): Promise<number> {
  const seq = ((await getMeta<number>(db, "outboxSeq")) ?? 0) + 1;
  await setMeta(db, "outboxSeq", seq);
  return seq;
}

/** Adds a document to the outbox (inside the caller's transaction when there is one). */
export async function addOutbox(db: PosDb, kind: OutboxKind, key: string, doc: OutboxEntry["doc"], extra: Partial<OutboxEntry> = {}): Promise<void> {
  const seq = await nextSeq(db);
  await db.outbox.add({ key, kind, doc, status: "pending", attempts: 0, seq, ...extra });
}

/**
 * The invoice and its number in one transaction: reads the counter, builds the invoice with the next number, adds it to the
 * outbox and only then stores the counter. Any failure aborts the whole transaction (the counter does not move).
 */
export async function commitNumbered<T extends OutboxEntry["doc"]>(
  db: PosDb,
  build: (counter: number) => { key: string; doc: T; extra?: Partial<OutboxEntry>; also?: () => Promise<unknown> },
): Promise<T> {
  return db.transaction("rw", [db.meta, db.outbox, db.shifts], async () => {
    // a device whose counter was lost (site data cleared, storage evicted) continues after the server's last number (E3-I9)
    const server = (await getMeta<PosCommon["terminal"]>(db, "terminal"))?.last_number;
    const local = (await getMeta<number>(db, "numberCounter")) ?? 0;
    const counter = Math.max(local, Number.isSafeInteger(server) && (server as number) > 0 ? (server as number) : 0) + 1;
    const { key, doc, extra, also } = build(counter);
    await addOutbox(db, "invoice", key, doc, extra);
    if (also) await also();
    await setMeta(db, "numberCounter", counter);
    return doc;
  });
}

/** Documents still to upload (pending, or sending when a run was cut off), oldest first. */
export async function pendingOutbox(db: PosDb, limit: number): Promise<OutboxRow[]> {
  const rows = await db.outbox.orderBy("seq").filter((r) => r.status === "pending" || r.status === "sending").limit(limit).toArray();
  return rows;
}

/**
 * Applies a pos_sync answer (rows matched to their results by protocol.matchResults). Only posted / duplicate make a document
 * synced; synced is final: a late or second answer never turns it back (E3-I1). syncedAt is the SERVER's time of the answer, the
 * same clock as a customer's snapshot (E3-I5).
 */
export async function applySyncResults(db: PosDb, matched: { row: { key: string }; result: SyncResult }[], serverTime: string): Promise<void> {
  await db.transaction("rw", db.outbox, db.meta, async () => {
    // fix round 1 (I2): the latest server time the device has heard (the till refuses to sell with a clock earlier than it)
    const last = await getMeta<string>(db, "lastServerAt");
    if (serverTime && !Number.isNaN(Date.parse(serverTime)) && (!last || Date.parse(serverTime) > Date.parse(last))) await setMeta(db, "lastServerAt", serverTime);
    for (const { row, result: r } of matched) {
      const cur = await db.outbox.get(row.key);
      if (!cur || cur.status === "synced") continue;
      if (isSynced(r.status)) {
        const review = reviewCodesOf(r);
        await db.outbox.update(row.key, {
          status: "synced", serverId: r.id, syncedAt: serverTime, lastError: undefined,
          issueId: review.length > 0 ? r.issue_id : undefined, reviewCodes: review.length > 0 ? review : undefined,
        });
      } else if (r.status === "rejected") {
        await db.outbox.update(row.key, { status: "rejected", issueId: r.issue_id, lastError: r.error_code ?? "VALIDATION_FAILED" });
      } else {
        await db.outbox.update(row.key, { status: "discarded", issueId: r.issue_id });
      }
    }
  });
}

/**
 * The oldest shift open or shift close the server refused (still unresolved): nothing newer may upload past it, because the server
 * replays the queue in order (a close before its open, or a new open while the old shift stays open, would be refused too: I-2).
 */
export async function heldBehind(db: PosDb): Promise<OutboxRow | null> {
  const rows = await db.outbox.where("status").equals("rejected").filter((r) => r.kind === "shift" || r.kind === "shift_close").toArray();
  return rows.sort((a, b) => a.seq - b.seq)[0] ?? null;
}

/**
 * fix round 1 (I1): a till of the first T005 build marked a held document (SUBSCRIPTION_READ_ONLY, never an issue) rejected and stopped
 * sending it. Those rows go back to pending, in their place, so they upload after a renewal; a rejection with an issue is left as it is.
 */
export async function releaseHeldRejects(db: PosDb): Promise<number> {
  return db.outbox
    .filter((r) => r.status === "rejected" && r.lastError === "SUBSCRIPTION_READ_ONLY" && !r.issueId)
    .modify({ status: "pending", lastError: undefined });
}

export async function purgeSynced(db: PosDb, nowMs: number, keepDays = 30): Promise<number> {
  const cutoff = new Date(nowMs - keepDays * 86_400_000).toISOString();
  return db.outbox.filter((r) => r.status === "synced" && (r.syncedAt ?? "") < cutoff).delete();
}

/**
 * The credit the server does not know about yet for a customer: the device's credit invoices still in the outbox, and those
 * synced after the cached balance was taken (the cached balance does not include them).
 */
export async function unreflectedCredit(db: PosDb, customerId: string, snapshotAt: string): Promise<Decimal> {
  const rows = await db.outbox.where("customerId").equals(customerId).toArray();
  return rows
    .filter((r) => r.kind === "invoice" && r.credit && (r.status === "pending" || r.status === "sending" || (r.status === "synced" && (r.syncedAt ?? "") >= snapshotAt)))
    .reduce((a, r) => a.plus(r.credit ?? "0"), new Decimal(0));
}

// ---------------------------------------------------------------- which terminal the database belongs to (nav round N3)
/**
 * The database is one per company and its outbox rows carry no terminal: whatever it holds is uploaded under the terminal id of the
 * page that opens it. So the database records its terminal (meta "owner"; an install from before this record counts the terminal of
 * its last bootstrap, meta "terminal") and a page opened as ANOTHER terminal of the same company:
 * - is refused while documents of the old terminal still wait to be uploaded (pending / sending): they would go under the new id;
 * - else starts clean: every store is emptied (the old terminal's catalog, counter, shifts, held carts and synced history) and the
 *   database now belongs to the new terminal, which bootstraps.
 * A database with no record at all adopts the terminal it is opened with. Check and reset run in ONE transaction (another tab cannot
 * add a document in between).
 */
export type TerminalClaim =
  | { ok: true; reset: false }
  /** a clean switch: what the old terminal left on the device that is gone now (held carts, a shift still open on the server) */
  | { ok: true; reset: true; from: { id: string; code: string | null; name: string | null }; heldCleared: number; shiftOpen: boolean }
  | { ok: false; owner: { id: string; code: string | null; name: string | null }; unsent: number };

export async function claimTerminal(db: PosDb, terminalId: string): Promise<TerminalClaim> {
  return db.transaction("rw", db.tables, async () => {
    const owner = await getMeta<string>(db, "owner");
    const last = await getMeta<PosCommon["terminal"]>(db, "terminal");
    const current = owner ?? last?.id ?? null;
    if (current === null || current === terminalId) {
      if (owner !== terminalId) await setMeta(db, "owner", terminalId);
      return { ok: true, reset: false } as const;
    }
    const unsent = await db.outbox.where("status").anyOf("pending", "sending").count();
    if (unsent > 0) {
      const named = last?.id === current ? last : null;
      return { ok: false, owner: { id: current, code: named?.code ?? null, name: named?.name ?? null }, unsent } as const;
    }
    const named = last?.id === current ? last : null;
    const heldCleared = await db.held.count();
    // the old terminal's shift the device still had open: it stays open on the server until a manager closes it there
    const shiftOpen = (await db.shifts.where("status").equals("open").count()) > 0;
    await Promise.all(db.tables.map((tb) => tb.clear()));
    await setMeta(db, "owner", terminalId);
    return { ok: true, reset: true, from: { id: current, code: named?.code ?? null, name: named?.name ?? null }, heldCleared, shiftOpen } as const;
  });
}

// ---------------------------------------------------------------- who sells and who uploads (owner decision O41, nav N4b)
/**
 * O41: the till sells only as the account signed in on the device, and the server refuses a document whose cashier is not the member
 * who uploads it (CASHIER_NOT_UPLOADER). `me` is that account's USER id (bootstrap / delta); its MEMBER id is remembered next to it
 * (meta "meMember"), so a device whose member list was wiped by a block still knows whose session it holds.
 */
export async function setSignedIn(db: PosDb, userId: string | null): Promise<void> {
  await db.transaction("rw", [db.meta, db.users], async () => {
    await setMeta(db, "me", userId);
    const u = userId ? await db.users.filter((x) => x.user_id === userId).first() : undefined;
    if (u) await setMeta(db, "meMember", { userId, memberId: u.member_id });
  });
}

/**
 * The till's sign-out (round 1, I4 / D4): the device forgets whose session it held (so the next page load waits for the server to name the
 * next account) and the carts parked on it (they are not carried over to another cashier). Returns how many carts were cleared.
 */
export async function forgetSignedIn(db: PosDb): Promise<number> {
  return db.transaction("rw", [db.meta, db.held], async () => {
    await setMeta(db, "me", null);
    await db.meta.delete("meMember");
    const carts = await db.held.count();
    await db.held.clear();
    return carts;
  });
}

/** The member signed in on the device (the cashier and the uploader), or null when the device does not know it. */
export async function signedInMember(db: PosDb): Promise<string | null> {
  const me = await getMeta<string | null>(db, "me");
  if (!me) return null;
  const u = await db.users.filter((x) => x.user_id === me).first();
  if (u) return u.member_id;
  const known = await getMeta<{ userId: string; memberId: string }>(db, "meMember");
  return known?.userId === me ? known.memberId : null;
}

/**
 * Whose document a queued row is (O41): the cashier it names (an invoice, a shift open), else the cashier of its shift (a drawer
 * movement, a shift close). A queue written before O41 is read the same way: its owner is the cashier recorded on its documents, so a
 * till that switched cashiers by POS PIN holds documents of several owners. null = the owner cannot be told (its shift is gone).
 */
export async function docOwner(db: PosDb, row: Pick<OutboxRow, "kind" | "doc">): Promise<string | null> {
  if (row.kind === "invoice" || row.kind === "shift") return (row.doc as { cashier_member_id?: string }).cashier_member_id ?? null;
  const shiftId = (row.doc as { shift_client_uuid?: string }).shift_client_uuid;
  if (!shiftId) return null;
  const shift = await db.shifts.get(shiftId);
  if (shift) return shift.cashier_member_id;
  const open = await db.outbox.get(shiftId);
  return open?.kind === "shift" ? (open.doc as PosShiftDoc).cashier_member_id : null;
}

/**
 * N4b round 2 (I-N1): a PARKED drawer movement. Another member's movement whose shift the server never had: its shift open was refused or
 * discarded, so the server can never attach it to that shift, and uploaded under anyone but its cashier it would post on the uploader
 * (SHIFT_UNKNOWN). It depends on nothing of the signed-in member's, so it neither counts as a foreign queue nor stops the signed-in
 * member's selling or uploads; it stays on the device and uploads when its own cashier signs in (posting on them: the right name).
 */
export async function isParked(db: PosDb, row: Pick<OutboxRow, "kind" | "doc" | "status">, me: string | null): Promise<boolean> {
  if (row.kind !== "cash_movement" || (row.status !== "pending" && row.status !== "sending")) return false;
  const owner = await docOwner(db, row);
  if (owner !== null && owner === me) return false;
  const shiftId = (row.doc as { shift_client_uuid?: string }).shift_client_uuid;
  const open = shiftId ? await db.outbox.get(shiftId) : undefined;
  return !!open && (open.status === "rejected" || open.status === "discarded");
}

/** The parked drawer movements (for the till to show: owner, in / out, amount). */
export async function parkedMovements(db: PosDb, me: string | null): Promise<{ key: string; owner: string | null; kind: "in" | "out"; amount: string }[]> {
  const rows = await db.outbox.where("kind").equals("cash_movement").filter((r) => r.status === "pending" || r.status === "sending").toArray();
  const out: { key: string; owner: string | null; kind: "in" | "out"; amount: string }[] = [];
  for (const r of rows.sort((a, b) => a.seq - b.seq)) {
    if (!(await isParked(db, r, me))) continue;
    const d = r.doc as PosCashMovementDoc;
    out.push({ key: r.key, owner: await docOwner(db, r), kind: d.kind, amount: d.amount });
  }
  return out;
}

/** Unsent documents that are not `me`'s: the first one's owner (null = unknown) and how many there are. null = none. */
export type ForeignQueue = { owner: string | null; count: number; key: string };

export async function foreignQueue(db: PosDb, me: string | null): Promise<ForeignQueue | null> {
  const rows = await db.outbox.orderBy("seq").filter((r) => r.status === "pending" || r.status === "sending").toArray();
  let first: { owner: string | null; key: string } | null = null;
  let count = 0;
  for (const r of rows) {
    const owner = await docOwner(db, r);
    if (owner !== null && owner === me) continue;
    if (await isParked(db, r, me)) continue; // waits for its own cashier without blocking anyone (round 2)
    count += 1;
    first ??= { owner, key: r.key };
  }
  return first ? { ...first, count } : null;
}

/** The unsent documents in queue order up to the first that is not `me`'s (the upload of `me`'s session never sends past it). */
export async function ownPrefix<T extends OutboxRow>(db: PosDb, rows: T[], me: string | null): Promise<T[]> {
  const out: T[] = [];
  for (const r of rows) {
    if (me !== null && (await isParked(db, r, me))) continue; // nothing of `me`'s depends on it (round 2)
    const owner = await docOwner(db, r);
    if (me === null || owner !== me) break;
    out.push(r);
  }
  return out;
}

/**
 * What the server's open shift says about the device's own (O41 item 3): a shift the device holds open that the server knows (its open
 * was answered posted before this answer was computed, or the device took it over from the server) and that the server no longer has
 * open was closed online (by a supervisor, pos_shift_close). It is marked closed here, with closed_remotely, so the till stops selling in
 * it and says so. A shift whose open the back office discarded (it never posted) is closed the same way. Its close never goes to the
 * queue: the server closed it. Returns the shift closed this way, if any.
 */
export async function reconcileOpenShift(db: PosDb, open: PosCommon["open_shift"], serverTime: string): Promise<LocalShift | null> {
  return db.transaction("rw", [db.shifts, db.outbox], async () => {
    const local = await db.shifts.where("status").equals("open").first();
    if (!local || open?.id === local.client_uuid) return null;
    const row = await db.outbox.get(local.client_uuid);
    const known = !row || (row.status === "synced" && (row.syncedAt ?? "") !== "" && (row.syncedAt as string) <= serverTime);
    const dropped = row?.status === "discarded";
    if (!known && !dropped) return null;
    if (await db.outbox.get(`close:${local.client_uuid}`)) return null;
    const closed: LocalShift = { ...local, status: "closed", closed_at: serverTime, closed_remotely: true };
    await db.shifts.put(closed);
    return closed;
  });
}

// ---------------------------------------------------------------- the server's open shift (E3-I9)
/**
 * The server has an open shift for this terminal and the device none (its storage was lost or cleared): the device continues that
 * shift instead of opening another one the server would refuse. A shift the device knows (open, or closed with its close still in
 * the queue) is never adopted again.
 */
export async function adoptServerShift(db: PosDb, open: PosCommon["open_shift"]): Promise<boolean> {
  if (!open) return false;
  return db.transaction("rw", [db.shifts], async () => {
    if (await db.shifts.get(open.id)) return false;
    if ((await db.shifts.where("status").equals("open").count()) > 0) return false;
    await db.shifts.put({
      client_uuid: open.id, cashier_member_id: open.cashier_member_id, opened_at: open.opened_at,
      opening_cash: new Decimal(open.opening_cash).toFixed(2), status: "open",
    });
    return true;
  });
}

// ---------------------------------------------------------------- a blocked device (TRD 04 §7, E3-I10)
/** partial (T005 task 2): SUBSCRIPTION_READ_ONLY for some documents only - the earlier ones were uploaded, the later ones wait in the queue */
export type Blocked = { code: string; at: string; partial?: boolean };

export const getBlocked = (db: PosDb) => getMeta<Blocked | null>(db, "blocked").then((b) => b ?? null);

/**
 * Selling stops: the server said the terminal was revoked, the member is out, the session ended or the subscription is read-only.
 * The queue is kept (it uploads after the next successful contact). With wipe, the members (their PIN hashes) and the customers
 * (balances, phones) are removed from the device at once; a later successful bootstrap brings them back.
 */
export async function setBlocked(db: PosDb, code: string, nowIso: string, wipe: boolean, partial = false): Promise<void> {
  await db.transaction("rw", [db.meta, db.users, db.customers], async () => {
    await setMeta(db, "blocked", partial ? { code, at: nowIso, partial } : { code, at: nowIso });
    if (wipe) {
      await db.users.clear();
      await db.customers.clear();
    }
  });
}

export async function clearBlocked(db: PosDb): Promise<void> {
  await db.meta.delete("blocked");
}
