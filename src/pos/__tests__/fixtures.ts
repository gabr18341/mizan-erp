import "fake-indexeddb/auto";
import bcrypt from "bcryptjs";
import { openPosDb, saveBootstrap, setMeta } from "../local-repository";
import type { PosDb } from "../local-repository";
import type { PosBootstrap, ServerItem } from "../types";

export const IDS = {
  company: "00000000-0000-4000-8000-000000000001",
  terminal: "00000000-0000-4000-8000-000000000002",
  branch: "00000000-0000-4000-8000-000000000003",
  list: "00000000-0000-4000-8000-000000000004",
  cashier: "00000000-0000-4000-8000-000000000010",
  manager: "00000000-0000-4000-8000-000000000011",
  cashCustomer: "00000000-0000-4000-8000-000000000020",
  credit: "00000000-0000-4000-8000-000000000021",
  tax: "00000000-0000-4000-8000-000000000030",
  owner: "00000000-0000-4000-8000-000000000012",
  expense: "00000000-0000-4000-8000-000000000060",
  unit: "00000000-0000-4000-8000-000000000300",
};

function item(n: number, code: string, price: string, extra: Partial<ServerItem> = {}): ServerItem {
  const id = `00000000-0000-4000-8000-0000000001${String(n).padStart(2, "0")}`;
  const unit = `00000000-0000-4000-8000-0000000002${String(n).padStart(2, "0")}`;
  return {
    id, code, name_ar: `صنف ${code}`, name_en: null, kind: "stock", base_unit_id: "00000000-0000-4000-8000-000000000300",
    price_currency: "SDG", tax_id: null, track_batches: false, is_weighed: false, scale_code: null, is_active: true,
    units: [{ id: unit, unit_id: "00000000-0000-4000-8000-000000000300", factor: 1, barcodes: [`62${String(n).padStart(11, "0")}`],
              prices: [{ price_list_id: IDS.list, price }] }],
    ...extra,
  };
}

export const ITEMS = {
  a: item(1, "A1", "5000"),
  b: item(2, "B1", "3000"),
  usd: item(3, "U1", "2", { price_currency: "USD" }),
  taxed: item(4, "T1", "1150", { tax_id: IDS.tax }),
  weighed: item(5, "W1", "2000", { is_weighed: true, scale_code: "123" }),
};

export function bootstrap(over: Partial<PosBootstrap> = {}): PosBootstrap {
  const hash = (pin: string) => bcrypt.hashSync(pin, 4);
  return {
    terminal: { id: IDS.terminal, code: "MAIN1", name: "جهاز 1", branch_id: IDS.branch, last_number: 0 },
    company: { id: IDS.company, name: "شركة", base_currency: "SDG", timezone: "Africa/Khartoum", logo_path: null, settings: { price_rounding_step: 50 } },
    subscription_ends_at: "2099-01-01T00:00:00Z",
    branch: { id: IDS.branch, code: "MAIN", name_ar: "الرئيسي", name_en: null, address: null, phone: null, settings: { max_discount_pct: 10 } },
    warehouse: { id: "00000000-0000-4000-8000-000000000040", code: "W", name_ar: "المخزن" },
    cash_account_id: "00000000-0000-4000-8000-000000000050",
    rates: { USD: "2650" },
    taxes: [{ id: IDS.tax, name_ar: "قيمة مضافة", rate: "15", is_inclusive: true, is_active: true }],
    units: [{ id: "00000000-0000-4000-8000-000000000300", name_ar: "قطعة", name_en: null, is_active: true }],
    cash_counters: [{ account_id: IDS.expense, kind: "expense", code: "5100", name_ar: "مصروفات نثرية", name_en: null }],
    price_lists: [{ id: IDS.list, name_ar: "عام", name_en: null, is_default: true }],
    users: [
      { member_id: IDS.cashier, user_id: "u1", name: "كاشير", role: "cashier", pos_pin_hash: hash("1234"), permissions: ["pos.use"] },
      { member_id: IDS.manager, user_id: "u2", name: "مدير", role: "branch_manager", pos_pin_hash: hash("4321"),
        permissions: ["pos.use", "pos.price.override", "pos.sync.resolve", "sales.discount.approve", "sales.credit.override"] },
      // the owner holds every right but set no POS PIN: may not approve offline
      { member_id: IDS.owner, user_id: "u3", name: null, role: "owner",
        permissions: ["pos.use", "pos.price.override", "pos.sync.resolve", "sales.discount.approve", "sales.credit.override"] },
    ],
    quick_buttons: [],
    open_shift: null,
    server_time: "2026-12-06T08:00:00Z",
    items: Object.values(ITEMS),
    stock: [{ item_id: ITEMS.a.id, qty: 100, batches: [] }],
    customers: [
      { id: IDS.cashCustomer, code: null, name: "عميل نقدي", phone: null, currency: "SDG", price_list_id: null, credit_limit: null,
        payment_terms_days: null, is_cash_customer: true, is_active: true, balance: 0 },
      { id: IDS.credit, code: "C1", name: "عميل آجل", phone: "0912345678", currency: "SDG", price_list_id: null, credit_limit: "100000",
        payment_terms_days: 30, is_cash_customer: false, is_active: true, balance: "60000" },
    ],
    ...over,
  };
}

let n = 0;
/**
 * A fresh database per test (fake-indexeddb keeps them in memory). me = the user signed in to the app on the device (the uploader):
 * the cashier's own account by default.
 */
export async function freshDb(over: Partial<PosBootstrap> = {}, me: string | null = "u1"): Promise<PosDb> {
  n += 1;
  const db = openPosDb(`${IDS.company}-${n}-${Math.random()}`);
  await saveBootstrap(db, bootstrap(over), "2026-12-06T08:00:00Z");
  await setMeta(db, "me", me);
  return db;
}
