import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import type { ShellPermissions } from "@/types/platform";
import { encodeAfter } from "../reports";
import { parseSlipId, slipHref, slipId, slipPrintHref, slipQuery, sourceHref } from "../slips";

const D = "aaaaaaaa-0000-4000-8000-00000000000d", W = "aaaaaaaa-0000-4000-8000-0000000000f1";
const key = { sourceType: "sales_invoice", sourceId: D, warehouseId: W, direction: "out" as const };

describe("a slip's address", () => {
  it("is its document, its warehouse and its direction, and reads back", () => {
    expect(parseSlipId(slipId(key))).toEqual(key);
    expect(slipPrintHref("c", slipId(key))).toBe(`${slipHref("c", slipId(key))}/print`);
  });
  it.each(["", "x", `sales_invoice.${D}.${W}`, `sales_invoice.${D}.${W}.up`, `sales_invoice.1.${W}.in`, `../x.${D}.${W}.in`, `sales_invoice.${D}.${W}.in.x`])("not a slip: %s", (v) => expect(parseSlipId(v)).toBeNull());
});

describe("the page's filters", () => {
  it("reads every filter; dates as typed; Arabic digits in a number", () => {
    const { query, errors, filtered } = slipQuery({ source: "pos", number: " INV-٠١٥٠ ", direction: "out", warehouse: W.toUpperCase(), item: "SUG1", user: D, from: "1/12/2026", to: "2026-12-25", after: encodeAfter({ at: "x", key: "y" }) });
    expect(errors).toEqual({});
    expect(filtered).toBe(true);
    expect(query).toEqual({ source: "pos", number: "INV-0150", direction: "out", warehouseId: W, itemCode: "SUG1", userId: D, from: "2026-12-01", to: "2026-12-25", after: { at: "x", key: "y" } });
  });
  it("a refused value is named and never sent", () => {
    const { query, errors, raw } = slipQuery({ source: "x", direction: "up", warehouse: "1", user: "2", from: "31/02/2026", number: "9".repeat(61), after: "%%" });
    expect(Object.keys(errors).sort()).toEqual(["after", "direction", "from", "number", "source", "user", "warehouse"]);
    expect(raw.from).toBe("31/02/2026");
    expect(query).toEqual({});
  });
  it("a period that ends before it starts is refused at its end; the branch and the page are not filters", () => {
    expect(slipQuery({ from: "2026-12-02", to: "2026-12-01" }).errors).toEqual({ to: "invalid" });
    expect(slipQuery({ branch: D, after: encodeAfter({ a: 1 }) }).filtered).toBe(false);
  });
});

/** Every source_type a migration gives private.apply_stock_move (the 9th argument, the word after the move type) or, since T012, private.reservation_move. */
function writtenSources(): string[] {
  const dir = path.resolve("supabase/migrations");
  const out = new Set<string>();
  for (const f of fs.readdirSync(dir)) {
    const sql = fs.readFileSync(path.join(dir, f), "utf8");
    for (const m of sql.matchAll(/:=\s*private\.apply_stock_move\(|perform private\.apply_stock_move\(/g)) {
      const call = sql.slice(m.index, m.index + 700);
      if (/'(?:reserve|release)', p_source_type|p_source_type, p_source_id/.test(call)) continue; // reservation_move's own calls: its callers name the source, read below
      const words = /'([a-z_]+)',\s*'([a-z_]+)',\s*v_/.exec(call);
      expect(words, `${f}: ${call.slice(0, 200)}`).not.toBeNull();
      out.add(words![2]);
    }
    // a reservation (reserve, release) is no slip; what is delivered, and what is put back, is
    for (const m of sql.matchAll(/:=\s*private\.reservation_move\(|perform private\.reservation_move\(/g)) {
      const words = /'(reserve|release|deliver|undeliver)',[^']*'([a-z_]+)'/.exec(sql.slice(m.index, m.index + 300));
      expect(words, `${f}: ${sql.slice(m.index, m.index + 200)}`).not.toBeNull();
      out.add(words![2]);
    }
  }
  return [...out].sort();
}

describe("each source leads to its document", () => {
  const all = { can: new Proxy({}, { get: () => true }) as ShellPermissions, allBranches: true };
  const none = { can: new Proxy({}, { get: () => false }) as ShellPermissions, allBranches: true };
  const PAGES: Record<string, string> = {
    opening_stock: "inventory/opening", opening_stock_undo: "inventory/opening", purchase_invoice: "purchases/invoices", purchase_return: "purchases/returns", sales_invoice: "sales/invoices", sales_return: "sales/returns",
    stock_adjustment: "inventory/write-offs", stock_adjustment_reversal: "inventory/write-offs", stock_count: "inventory/counts", stock_transfer: "inventory/transfers", stock_transfer_cancel: "inventory/transfers", stock_voucher: "inventory/issue-vouchers",
    delivery_note: "inventory/deliveries", receipt_note: "inventory/receipts",
  };
  it("the sources the migrations write are the ones known here and in report_stock_slips: a new one must be decided", () => {
    expect(writtenSources()).toEqual(Object.keys(PAGES).sort());
    const known = /c_known constant text\[\] := array\[([^\]]+)\]/.exec(fs.readFileSync(path.resolve("supabase/migrations/20270131000005_receipt_reports.sql"), "utf8").replace(/\/\*[\s\S]*?\*\//g, ""))![1];
    expect([...known.matchAll(/'([a-z_]+)'/g)].map((m) => m[1]).sort()).toEqual(Object.keys(PAGES).sort());
  });
  it.each(Object.entries({ ...PAGES, pos_shift: "sales/pos-shifts" }))("%s", (sourceType, page) => {
    expect(sourceHref("c", { ...key, sourceType }, all)).toBe(`/c/${page}/${D}`);
    expect(sourceHref("c", { ...key, sourceType }, none), "no right: the number alone").toBeNull();
    const route = page.startsWith("sales") || page.startsWith("purchases") || page.startsWith("inventory") ? path.resolve("src/app/(app)/[companyId]", page, "[id]", "page.tsx") : "";
    expect(fs.existsSync(route), route).toBe(true);
  });
  it("a manual receipt opens under its own screens; an unknown source has no page", () => {
    expect(sourceHref("c", { ...key, sourceType: "stock_voucher", direction: "in" }, all)).toBe(`/c/inventory/receipt-vouchers/${D}`);
    expect(sourceHref("c", { ...key, sourceType: "imported_stock" }, all)).toBeNull();
  });
  it("a purchase needs the cost too, an opening stock every branch, and customers alone open no invoice", () => {
    const can = (on: string[]) => ({ can: new Proxy({}, { get: (_t, k) => on.includes(String(k)) }) as ShellPermissions, allBranches: false });
    expect(sourceHref("c", { ...key, sourceType: "purchase_invoice" }, can(["purchaseInvoice"]))).toBeNull();
    expect(sourceHref("c", { ...key, sourceType: "opening_stock" }, can(["stockOpening", "costView"]))).toBeNull();
    expect(sourceHref("c", key, can(["customersView"]))).toBeNull();
    expect(sourceHref("c", key, can(["salesPost"]))).toBe(`/c/sales/invoices/${D}`);
  });
});
