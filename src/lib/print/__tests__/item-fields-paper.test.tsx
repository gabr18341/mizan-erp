import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/anon", async () => (await import("./paper")).mocks.supabase);
vi.mock("@/lib/supabase/server", async () => (await import("./paper")).mocks.supabase);
vi.mock("next-intl/server", async () => (await import("./paper")).mocks.intlServer);
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("./paper-intl")).intl }));
vi.mock("next/navigation", async () => (await import("./paper")).mocks.navigation);
vi.mock("next/server", async (real) => ({ ...(await real<object>()), connection: async () => {} }));
vi.mock("@/app/(app)/[companyId]/shell-data", async () => (await import("./paper")).mocks.shell);

import TransferPage from "@/app/(app)/[companyId]/inventory/transfers/[id]/page";
import OrderPage from "@/app/(app)/[companyId]/purchases/orders/[id]/page";
import SharePage from "@/app/share/[token]/page";
import { sampleShell } from "@/app/design/sample";
import { at, db, paperOf, reset, route } from "./paper";

// T009: the customs code and the load of an order and a transfer. Nothing is added to a paper whose items have none.
const C = "33333333-3333-4333-8333-333333333333", D = "aaaaaaaa-0000-4000-8000-00000000000d";
const [B1, B2] = sampleShell.branches.map((b) => b.id);
const company = { name: "الاسم التجاري", legal_name: "شركة البائع", name_en: null, tax_number: "TAX-1", commercial_registration: null, address: null, city: null, country: null, phone: null, email: null };
const load = (rows: string[][]) => rows.flat().filter((r) => /^(الوزن|الحجم|Total (weight|volume))/.test(r));
type Fields = { weight_kg?: number | null; volume_m3?: number | null; hs_code?: string | null };
const item = (id: string, name: string, f: Fields) => ({ id, code: id.toUpperCase(), name_ar: name, name_en: null, base_unit_id: "u1", track_batches: false, is_weighed: false, weight_kg: null, volume_m3: null, hs_code: null, ...f });

beforeEach(() => {
  reset();
  at.shell = { ...sampleShell, can: new Proxy({}, { get: () => true }) };
  db.tables = { companies: [{ id: C, ...company, logo_path: null, timezone: "Africa/Khartoum" }], units: [{ id: "u1", name_ar: "كيس", name_en: null, allows_fractions: false }, { id: "u2", name_ar: "طبلية", name_en: null, allows_fractions: false }],
    warehouses: [{ id: "w1", code: "W1", name_ar: "المخزن", name_en: null, branch_id: B1, is_active: true, address: null }, { id: "w2", code: "W2", name_ar: "الثاني", name_en: null, branch_id: B2, is_active: true, address: null }],
    branches: [], company_members: [], batches: [] };
});

describe("a purchase order in the app", () => {
  const order = async (a: Fields, b: Fields, kind: string | null) => {
    db.tables = { ...db.tables, items: [item("i1", "أسمنت", a), item("i2", "حديد", b)],
      suppliers: [{ id: "s1", name: "المورد", is_active: true, payment_terms_days: 0, supplier_kind: kind }],
      purchase_orders: [{ id: D, number: "PO-9", status: "sent", source: "manual", supplier_id: "s1", order_date: "2026-12-05", expected_date: null, currency: "SDG", warehouse_id: "w1", branch_id: B1, notes: null, close_reason: null, party_snapshot: null, seller_snapshot: null }],
      purchase_order_lines: [{ id: "a", order_id: D, line_no: 1, item_id: "i1", unit_id: "u2", qty: 3, factor: 40, base_qty: 120, unit_cost: 8123, received_qty: 0, note: null }, { id: "b", order_id: D, line_no: 2, item_id: "i2", unit_id: "u1", qty: 2, factor: 1, base_qty: 2, unit_cost: 1, received_qty: 0, note: null }] };
    return paperOf(await route(OrderPage, { companyId: C, id: D }));
  };
  it("the load in the base unit, and what it leaves out; the code for an imported supplier", async () => {
    const p = await order({ weight_kg: 50, volume_m3: 0.0333, hs_code: "252329" }, { weight_kg: 0.5 }, "imported");
    expect(load(p.boxes)).toEqual(["الوزن الكلي: 6,001 كجم", expect.stringMatching(/^الحجم الكلي: 3\.996 م³\s*\(بلا الأصناف التي لم يُسجَّل لها\)$/)]);
    const table = Object.values(p.tables)[0].join("|");
    expect(table).toContain("البند الجمركي");
    expect(table).toContain("252329");
  });
  it.each([["local"], [null]])("no code for a supplier of kind %s", async (kind) => {
    const p = await order({ hs_code: "252329" }, {}, kind);
    expect(JSON.stringify(p)).not.toMatch(/252329|البند الجمركي/);
    expect(load(p.boxes)).toEqual([]);
  });
});

describe("a purchase order's link", () => {
  const shared = async (document: object, hs?: string) => {
    db.rpc.public_document_view = { type: "purchase_order", company, branch: null, supplier: { name: "المورد" }, document: { number: "PO-1", date: "2026-12-05", expected_date: null, status: "sent", notes: null, ...document },
      lines: [{ line_no: 1, item_name_ar: "أسمنت", item_name_en: null, unit_name_ar: "كيس", unit_name_en: null, qty: 9, ...(hs ? { hs_code: hs } : {}) }] };
    return paperOf(await route(SharePage, { token: "t" }));
  };
  it("prints what the server sends", async () => {
    const p = await shared({ weight_kg: 1200.5, weight_partial: false, volume_m3: 0.25, volume_partial: true }, "847130");
    expect(load(p.boxes)).toEqual(["الوزن الكلي: 1,200.5 كجم", expect.stringMatching(/^الحجم الكلي: 0\.25 م³\s*\(بلا/)]);
    expect(Object.values(p.tables)[0].join("|")).toMatch(/البند الجمركي.*847130/);
  });
  it("and nothing for an order of before", async () => {
    const p = await shared({});
    expect(load(p.boxes)).toEqual([]);
    expect(Object.values(p.tables)[0].join("|")).not.toContain("البند الجمركي");
  });
});

it("a transfer: the load of what was sent; none without a weight", async () => {
  const transfer = async (f: Fields) => {
    db.tables = { ...db.tables, items: [item("i1", "أسمنت", f)],
      stock_transfers: [{ id: D, number: "TRF-9", status: "sent", source_warehouse_id: "w1", dest_warehouse_id: "w2", source_branch_id: B1, dest_branch_id: B2, note: null, auto_receive: false, created_at: "2026-12-01T08:00:00Z", sent_at: "2026-12-02T08:00:00Z", updated_at: null, doc_date: "2026-12-02" }],
      stock_transfer_lines: [{ id: "1", transfer_id: D, line_no: 1, item_id: "i1", unit_id: "u2", factor: 40, qty: 2, base_qty: 80, batch_id: null, note: null }] };
    db.rpc.stock_transfer_destinations = [];
    return load((await paperOf(await route(TransferPage, { companyId: C, id: D }))).boxes);
  };
  expect(await transfer({ weight_kg: 50, volume_m3: 0.0333 })).toEqual(["الوزن الكلي: 4,000 كجم", "الحجم الكلي: 2.664 م³"]);
  expect(await transfer({})).toEqual([]);
});
