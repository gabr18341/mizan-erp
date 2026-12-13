"use client";

import { useEffect, useState } from "react";
import { PosTill } from "@/features/pos/components/PosTill";
import type { PosClient } from "@/pos/client-service";
import { PosDb, saveBootstrap, setMeta } from "@/pos/local-repository";
import type { Terminal, TerminalStatus } from "@/pos/terminal";
import { DESIGN_DB, ITEMS, SAMPLE, sampleBootstrap } from "./pos-sample";

/**
 * The real till (PosTill) over sample data, with no server: its own IndexedDB database (mizan-pos-design, rebuilt at every load, never a
 * company's), an open shift and, unless `empty`, a few lines in the cart. The terminal is a stand-in that uploads nothing; a sale made here
 * stays in this database's outbox.
 */
export function PosPreview({ empty, offline, big = false }: { empty: boolean; offline: boolean; big?: boolean }) {
  const [db, setDb] = useState<PosDb | null>(null);
  useEffect(() => {
    let live = true;
    if (!seeding || seeding.big !== big) seeding = { big, db: seedDb(big) };
    void seeding.db.then((d) => { if (live) setDb(d); });
    return () => { live = false; };
  }, [big]);
  if (!db) return null;

  const noop = () => {};
  const terminal = {
    db, afterSave: noop, shiftOpened: noop, dismissShiftClosed: noop, stop: noop,
    refresh: async () => {}, retry: async () => {}, refreshCounts: async () => {}, uploadForeign: async () => ({ offline: true }) as const,
  } as unknown as Terminal;
  const status: TerminalStatus = {
    phase: "ready", online: !offline, syncing: false, pending: offline ? 3 : 0, rejected: 0, review: 0, identity: "confirmed", me: SAMPLE.cashierUser,
    unsent: offline ? 3 : 0, heldCarts: 0, shiftOpen: true, parked: [], dataVersion: 1, persisted: true,
  };
  return (
    <PosTill terminal={terminal} status={status} cashierMemberId={SAMPLE.cashier} onSignOut={async () => false}
      seedCart={empty ? undefined : seed} />
  );
}

/** one rebuild per page load (React may run the effect twice in development) */
let seeding: { big: boolean; db: Promise<PosDb> } | null = null;
async function seedDb(big: boolean): Promise<PosDb> {
  await new PosDb(DESIGN_DB).delete();
  const fresh = new PosDb(DESIGN_DB);
  await saveBootstrap(fresh, sampleBootstrap(big), new Date().toISOString());
  await setMeta(fresh, "me", SAMPLE.cashierUser);
  await fresh.shifts.put({ client_uuid: "d0000000-0000-7000-8000-000000000001", cashier_member_id: SAMPLE.cashier,
    opened_at: new Date(Date.now() - 3 * 3_600_000).toISOString(), opening_cash: "20000.00", status: "open" });
  return fresh;
}

/** rice x2, a carton of oil, ten loaves, 1.5 kg of loose fava beans and a top-up whose price is typed */
async function seed(pos: PosClient) {
  await pos.addItem(ITEMS.rice.id);
  await pos.addItem(ITEMS.rice.id);
  await pos.addItem(ITEMS.oil.id, ITEMS.oil.units[1].id);
  const bread = await pos.addItem(ITEMS.bread.id);
  if (bread) pos.setQty(bread.id, "10");
  const fava = await pos.addItem(ITEMS.fava.id);
  if (fava) pos.setQty(fava.id, "1.5");
  await pos.addItem(ITEMS.recharge.id);
}
