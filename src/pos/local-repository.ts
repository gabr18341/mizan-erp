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
  ServerCustomer,
  ServerItem,
  SyncResult,
} from "./types";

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

const localCustomer = (c: ServerCustomer, at: string): LocalCustomer => ({
  ...c,
  credit_limit: dec(c.credit_limit),
  balance: new Decimal(c.balance).toString(),
  snapshot_at: at,
});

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

const CATALOG = (db: PosDb) => [db.meta, db.items, db.barcodes, db.prices, db.rates, db.stock, db.customers, db.users, db.taxes, db.quickButtons, db.settings];

/** Replaces every reference store with a pos_bootstrap answer (the outbox, shifts and held carts are kept). */
export async function saveBootstrap(db: PosDb, b: PosBootstrap, nowIso: string): Promise<void> {
  await db.transaction("rw", CATALOG(db), async () => {
    await Promise.all([db.items.clear(), db.barcodes.clear(), db.prices.clear(), db.stock.clear(), db.customers.clear()]);
    await putCommon(db, b);
    await replaceItems(db, b.items);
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
    await db.customers.bulkPut(b.customers.map((c) => localCustomer(c, b.server_time)));
    await setMeta(db, "lastBootstrapAt", nowIso);
  });
}

/** Applies a pos_delta answer: changed items and customers, the common part in full, and the issues the server closed. */
export async function saveDelta(db: PosDb, d: PosDelta): Promise<void> {
  await db.transaction("rw", [...CATALOG(db), db.outbox], async () => {
    await putCommon(db, d);
    await replaceItems(db, d.items);
    if (d.deleted_items.length > 0) {
      await db.items.bulkDelete(d.deleted_items);
      await db.barcodes.where("item_id").anyOf(d.deleted_items).delete();
      await db.prices.where("item_id").anyOf(d.deleted_items).delete();
    }
    // a customer's cached balance stays the bootstrap's unless the customer itself changed (TRD 04 §3)
    for (const c of d.customers) {
      const old = await db.customers.get(c.id);
      await db.customers.put(localCustomer(c, old?.snapshot_at ?? d.server_time));
    }
    for (const i of d.issues) {
      const row = await db.outbox.get(i.client_uuid);
      if (!row || (row.status !== "rejected" && row.status !== "pending")) continue;
      await db.outbox.update(i.client_uuid, i.status === "resolved"
        ? { status: "synced", serverId: i.invoice_id ?? row.serverId, syncedAt: d.server_time }
        : i.status === "discarded" ? { status: "discarded" } : {});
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
    const counter = ((await getMeta<number>(db, "numberCounter")) ?? 0) + 1;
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

/** Applies a pos_sync answer. Only posted / duplicate make a document synced; it is kept 30 days, then purged. */
export async function applySyncResults(db: PosDb, results: SyncResult[], nowIso: string): Promise<void> {
  await db.transaction("rw", db.outbox, async () => {
    for (const r of results) {
      const key = r.client_uuid;
      if (!(await db.outbox.get(key))) continue;
      if (r.status === "posted" || r.status === "duplicate") {
        await db.outbox.update(key, { status: "synced", serverId: r.id, syncedAt: nowIso, lastError: undefined });
      } else if (r.status === "rejected") {
        await db.outbox.update(key, { status: "rejected", issueId: r.issue_id, lastError: r.error_code });
      } else {
        await db.outbox.update(key, { status: "discarded", issueId: r.issue_id });
      }
    }
  });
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
