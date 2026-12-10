import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import type { ActionResult } from "@/lib/actions/result";
import { canFix, FIXES, fixHref, fixOf } from "../fix-links";
import type { FixId } from "../fix-links";
import { notedResult, noteResult } from "../fix-note";

// nav round N3: every message that sends the user elsewhere carries its action (fix link) or says who can.
const fail = (code: string, detail?: unknown) => ({ ok: false, code, detail }) as ActionResult<unknown>;
const field = (f: string, c: string, extra: Record<string, unknown> = {}) => fail("VALIDATION_FAILED", { errors: [{ field: f, code: c, ...extra }] });
const has = (cat: unknown, path: string) => path.split(".").reduce<unknown>((o, k) => (o as Record<string, unknown> | undefined)?.[k], cat) !== undefined;

describe("the server refusals of list C map to the page that fixes them", () => {
  const cases: [string, ActionResult<unknown>, FixId][] = [
    ["C15 no dollar rate", field("exchange_rate", "missing"), "rate"],
    ["C20 the item's tax is stopped", field("tax_id", "item_tax_inactive", { line: 1 }), "taxes"],
    ["C21 no SDG box for the change", field("payments", "change_box_missing"), "cash"],
    ["C28 the operation's account is not linked", field("account_mapping", "missing"), "mappings"],
    ["C33 closed period", fail("PERIOD_CLOSED", { date: "2026-01-05" }), "periods"],
    ["C34 no fiscal year (form)", field("fiscal_year", "no_fiscal_period"), "periods"],
    ["C34 no fiscal year (date)", field("date", "no_fiscal_period"), "periods"],
    ["C34 no fiscal year (document date)", field("doc_date", "no_fiscal_period"), "periods"],
    ["C35 January closed for the opening", field("entry_date", "period_closed"), "periods"],
    ["C38 the reason has no account", field("header.reason_id", "account_not_mapped"), "reasons"],
    ["C38 the reason's account is no longer valid", field("header.reason_id", "account_invalid"), "reasons"],
    ["C39 the warehouse is stopped", field("header.warehouse_id", "inactive"), "warehouses"],
    ["C40 no retail price list (import)", field("import.price_retail", "no_price_list", { row: 3 }), "priceLists"],
    ["C40 no wholesale price list (import)", field("import.price_wholesale", "no_price_list", { row: 3 }), "priceLists"],
    ["C5 a terminal not approved", fail("TERMINAL_NOT_ACTIVE"), "terminals"],
    ["E1 stock short", fail("INSUFFICIENT_STOCK", { item_id: "i" }), "stockIn"],
    ["tier 3 a USD customer's opening collected in SDG", field("currency", "usd_required_for_opening_balance"), "cash"],
    ["tier 3 «ask the owner»", fail("INSUFFICIENT_PERMISSION", { permission: "x" }), "roles"],
  ];
  for (const [name, result, id] of cases) it(name, () => expect(fixOf(result)?.id).toBe(id));

  it("the first field error with a fix wins; indexes of nested fields do not matter", () => {
    expect(fixOf(fail("VALIDATION_FAILED", { errors: [{ field: "amount", code: "invalid" }, { field: "units[2].x", code: "y" }, { field: "exchange_rate", code: "missing" }] }))?.id).toBe("rate");
    expect(fixOf(field("header[0].warehouse_id", "inactive"))?.id).toBe("warehouses");
  });

  it("nothing for a success, a refusal with no page to fix it, or a malformed detail", () => {
    expect(fixOf({ ok: true, data: null, warnings: [] })).toBeNull();
    expect(fixOf(undefined)).toBeNull();
    expect(fixOf(field("amount", "invalid"))).toBeNull();
    expect(fixOf(fail("VALIDATION_FAILED", { errors: "x" }))).toBeNull();
    expect(fixOf(fail("NOT_FOUND"))).toBeNull();
  });
});

describe("every fix has its words in both languages", () => {
  // the fixes whose flag a member always holds where the message shows (no «who can» needed)
  const noWho = new Set<FixId>(["negativeStock", "posPin", "drafts", "newSale"]);
  for (const id of Object.keys(FIXES) as FixId[]) {
    it(id, () => {
      for (const cat of [ar, en]) {
        if (FIXES[id].to !== null) expect(has(cat, `fix.${id}.label`), `fix.${id}.label`).toBe(true);
        if (!noWho.has(id)) expect(has(cat, `fix.${id}.who`), `fix.${id}.who`).toBe(true);
      }
    });
  }
  it("the way back has its words", () => {
    for (const cat of [ar, en]) expect(has(cat, "fix.returnHint") && has(cat, "fix.returnBack")).toBe(true);
  });
});

describe("the link: the page under the company, with the way back", () => {
  it("a page, with ?return= appended (or &return= after its own query)", () => {
    expect(fixHref("c1", { id: "periods" }, "/c1/expense")).toBe("/c1/accounting/periods?return=%2Fc1%2Fexpense");
    expect(fixHref("c1", { id: "drafts" }, "/c1/sales/new?draft=d")).toBe("/c1/sales/invoices?tab=drafts&return=%2Fc1%2Fsales%2Fnew%3Fdraft%3Dd");
    expect(fixHref("c1", { id: "warehouses" })).toBe("/c1/inventory/warehouses");
  });
  it("a record's page needs the record; the rate is the shell's dialog; the mappings screen", () => {
    expect(fixHref("c1", { id: "itemPrice", recordId: "i9" }, null)).toBe("/c1/inventory/items/i9");
    expect(fixHref("c1", { id: "itemPrice" })).toBeNull();
    expect(fixHref("c1", { id: "rate" }, "/c1/sales/new")).toBe("");
    // C28: the mappings screen exists since nav round N4 (it was "no page yet", null, before)
    expect(fixHref("c1", { id: "mappings" }, "/c1/sales/new")).toBe("/c1/accounting/mappings?return=%2Fc1%2Fsales%2Fnew");
  });
});

describe("who may follow the link (the shell's flags; the page and the RPC decide)", () => {
  it("each fix asks for its page's flag", () => {
    expect(canFix({ periods: true }, "periods")).toBe(true);
    expect(canFix({ periods: false, accounts: true }, "periods")).toBe(false);
    expect(canFix({ rates: true }, "rate")).toBe(true);
    expect(canFix({}, "rate")).toBe(false);
    expect(canFix({ accounts: true }, "cash")).toBe(true);
    expect(canFix({ settings: true }, "warehouses")).toBe(true);
    expect(canFix({ settings: true, accountingSettings: false }, "reasons")).toBe(false);
    expect(canFix({ accountingSettings: true }, "reasons")).toBe(true);
    expect(canFix({ pricesManage: true }, "itemPrice")).toBe(true);
    expect(canFix({ posSyncResolve: false }, "posReview")).toBe(false);
    expect(canFix({ terminals: true }, "terminals")).toBe(true);
    expect(canFix({ stockVoucher: true }, "stockIn")).toBe(true);
    expect(canFix({ salesPost: true }, "newSale")).toBe(true);
  });
});

describe("the note the error hook leaves under a sentence", () => {
  it("keeps a refusal under its sentence; a success or no sentence is not kept", () => {
    const r = fail("PERIOD_CLOSED");
    noteResult("الفترة مقفلة", r);
    expect(notedResult("الفترة مقفلة")).toBe(r);
    noteResult("حُفظ", { ok: true, data: null, warnings: [] });
    expect(notedResult("حُفظ")).toBeUndefined();
    noteResult(null, r);
    expect(notedResult(null)).toBeUndefined();
    // the latest refusal said with the same sentence is the one on screen
    const r2 = fail("PERIOD_CLOSED", { date: "2026-02-01" });
    noteResult("الفترة مقفلة", r2);
    expect(notedResult("الفترة مقفلة")).toBe(r2);
  });
});
