import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import type { ActionResult } from "@/lib/actions/result";
import { BY_CODE, BY_FIELD, canFix, FIXES, fixHref, fixOf } from "../fix-links";
import type { FixId } from "../fix-links";

// nav round N3: every message that sends the user elsewhere carries its action (fix link) or says who can.
const fail = (code: string, detail?: unknown) => ({ ok: false, code, detail }) as ActionResult<unknown>;
const field = (f: string, c: string, extra: Record<string, unknown> = {}) => fail("VALIDATION_FAILED", { errors: [{ field: f, code: c, ...extra }] });
const has = (cat: unknown, path: string) => path.split(".").reduce<unknown>((o, k) => (o as Record<string, unknown> | undefined)?.[k], cat) !== undefined;

const ROOT = join(__dirname, "../../../..");
const SQL = readdirSync(join(ROOT, "supabase/migrations")).filter((f) => f.endsWith(".sql")).map((f) => readFileSync(join(ROOT, "supabase/migrations", f), "utf8")).join("\n");

/**
 * Every server refusal of list C (nav-audit.md) and of the later rows that has a code, with the fix its message must carry. The map
 * must answer each, and must hold nothing else (review N3 m-4: no dead keys): a missing or an extra entry fails here.
 */
const LIST_C: [row: string, field: string | null, code: string, fix: FixId][] = [
  ["C5 terminal not approved", null, "TERMINAL_NOT_ACTIVE", "terminals"],
  ["C15 no dollar rate", "exchange_rate", "missing", "rate"],
  ["C20 the item's tax is stopped", "tax_id", "item_tax_inactive", "taxes"],
  ["C21 no SDG box for the change", "payments", "change_box_missing", "cash"],
  ["C28 the operation's account is not linked", "account_mapping", "missing", "mappings"],
  ["C33 closed period (the owner reopens)", null, "PERIOD_CLOSED", "reopen"],
  ["C34 no fiscal year (date)", "date", "no_fiscal_period", "periods"],
  ["C34 no fiscal year (document date)", "doc_date", "no_fiscal_period", "periods"],
  ["C34 no fiscal year (form)", "fiscal_year", "no_fiscal_period", "periods"],
  ["C35 January closed for the opening (the owner reopens)", "entry_date", "period_closed", "reopen"],
  ["C38 the reason has no account", "reason_id", "account_not_mapped", "reasons"],
  ["C38 the reason's account is no longer valid", "reason_id", "account_invalid", "reasons"],
  ["C38 the reason is stopped", "reason_id", "inactive", "reasons"],
  ["C39 the warehouse is stopped", "warehouse_id", "inactive", "warehouseStopped"],
  ["C39 a transfer's source warehouse is stopped", "source_warehouse_id", "inactive", "warehouseStopped"],
  ["C39 a transfer's destination warehouse is stopped", "dest_warehouse_id", "inactive", "warehouseStopped"],
  ["Task 9 a quote's branch has no default sales warehouse (convert)", "warehouse_id", "required", "warehouses"],
  ["Task 9 fix 1 a quote's customer is stopped (convert)", "customer_id", "inactive", "customer"],
  ["Task 9 fix 1 a quote's customer is closed to its branch (convert)", "customer_id", "branch_not_allowed", "customer"],
  ["Task 9 fix 1 a quote's customer has another currency now (convert)", "currency", "mismatch", "customer"],
  ["Task 9 fix 1 an item of the quote is stopped (convert)", "item_id", "inactive", "item"],
  ["C40 no retail price list (import)", "price_retail", "no_price_list", "priceLists"],
  ["C40 no wholesale price list (import)", "price_wholesale", "no_price_list", "priceLists"],
  ["E1 stock short", null, "INSUFFICIENT_STOCK", "stockIn"],
  ["tier 3 a USD customer's opening collected in SDG", "currency", "usd_required_for_opening_balance", "cash"],
  ["tier 3 «ask the owner»", null, "INSUFFICIENT_PERMISSION", "roles"],
  ["T005 10b a branch beyond the paid limit", "max_branches", "limit", "subscription"],
  ["T005 10b a member beyond the paid limit", "max_users", "limit", "subscription"],
  ["T005 10b a terminal beyond the paid limit", "max_terminals", "limit", "subscription"],
  ["T005 10b the company is read-only", null, "SUBSCRIPTION_READ_ONLY", "subscription"],
  ["T005 10b fix 1 more active branches than the request grants", "extra_branches", "below_usage", "branches"],
  ["T005 10b fix 1 more seats than the request grants", "extra_users", "below_usage", "members"],
  ["T005 11 a stopped supplier on a purchase order or invoice", "supplier_id", "inactive", "supplier"],
  ["T005 11 no earned-discount account (4214) for a supplier payment", "discount_earned", "account_missing", "accounts"],
  ["T005 12 a stopped leave type on attendance", "leave_type_id", "inactive", "hrSettings"],
  ["T005 12 a day of a month an approved payroll holds", "day", "payroll_approved", "payroll"],
  ["T005 12 an advance from a dollar box", "cash_account_id", "currency_mismatch", "cash"],
];

describe("the server refusals of list C map to the page that fixes them", () => {
  for (const [row, f, code, id] of LIST_C) {
    it(row, () => expect(fixOf(f === null ? fail(code) : field(f, code, { line: 1 }))?.id).toBe(id));
  }
  it("the map holds exactly these (no dead key, no missing one)", () => {
    expect(Object.keys(BY_FIELD).sort()).toEqual(LIST_C.filter((r) => r[1] !== null).map((r) => `${r[1]}/${r[2]}`).sort());
    expect(Object.keys(BY_CODE).sort()).toEqual(LIST_C.filter((r) => r[1] === null).map((r) => r[2]).sort());
  });
  it("every field and code of the map is one the server raises (read from the migrations)", () => {
    for (const key of Object.keys(BY_FIELD)) {
      const [f, c] = key.split("/");
      expect(SQL.includes(`'${f}'`), `field ${f}`).toBe(true);
      expect(SQL.includes(`'${c}'`), `code ${c}`).toBe(true);
    }
    for (const c of Object.keys(BY_CODE)) expect(SQL.includes(`'${c}'`), c).toBe(true);
  });
  it("the first field error with a fix wins; indexes of nested fields do not matter", () => {
    expect(fixOf(fail("VALIDATION_FAILED", { errors: [{ field: "amount", code: "invalid" }, { field: "exchange_rate", code: "missing" }] }))?.id).toBe("rate");
    expect(fixOf(field("warehouse_id[0]", "inactive"))?.id).toBe("warehouseStopped");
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
  // the fixes whose flag a member always holds where the message shows, or whose message already names who does it
  const noWho = new Set<FixId>(["negativeStock", "posPin", "drafts", "reopen", "customers"]);
  for (const id of Object.keys(FIXES) as FixId[]) {
    it(id, () => {
      for (const cat of [ar, en]) {
        expect(has(cat, `fix.${id}.label`), `fix.${id}.label`).toBe(true);
        if (!noWho.has(id)) expect(has(cat, `fix.${id}.who`), `fix.${id}.who`).toBe(true);
      }
    });
  }
  it("the way back has its words", () => {
    for (const cat of [ar, en]) expect(has(cat, "fix.returnHint") && has(cat, "fix.returnBack")).toBe(true);
  });
});

describe("a fix any one of whose flags is enough (T005 Task 11 fix round 1, M-7)", () => {
  it("the write-offs list: whoever prepares or approves a write-off; nobody else", () => {
    expect(canFix({ can: { stockTransfer: true } }, "writeOffs")).toBe(true);
    expect(canFix({ can: { stockAdjust: true } }, "writeOffs")).toBe(true);
    expect(canFix({ can: { inventory: true } }, "writeOffs")).toBe(false);
    // the rule of all flags stays for the others
    expect(canFix({ can: { stockOpening: true } }, "stockOpening")).toBe(false);
  });
});

describe("a closed period is reopened by the owner only (review N3 I-2)", () => {
  it("the accountant (period close) is not sent to a page where he cannot reopen; the owner is", () => {
    expect(canFix({ can: { periods: true } }, "reopen")).toBe(false);
    expect(canFix({ can: { periods: true }, owner: true }, "reopen")).toBe(true);
    // a missing fiscal year stays the periods page of whoever manages them
    expect(canFix({ can: { periods: true } }, "periods")).toBe(true);
  });
  it("every closed-period sentence names the owner, never the accountant", () => {
    for (const k of ["PERIOD_CLOSED", "periodClosedOn", "periodClosedDate", "voucher.periodClosed", "form.entry_date.period_closed"]) {
      const text = k.split(".").reduce<unknown>((o, x) => (o as Record<string, unknown>)[x], ar.errors) as string;
      expect(text, k).toContain("المالك");
      expect(text, k).not.toMatch(/من المحاسب|المحاسب فتح/);
    }
    expect(ar.expense.periodClosed).toContain("المالك");
    // where the date can be changed, that is said first
    expect(ar.errors.periodClosedOn.indexOf("غيّر التاريخ")).toBeLessThan(ar.errors.periodClosedOn.indexOf("المالك"));
  });
});

describe("the link: the page under the company, with the way back", () => {
  it("a page, with ?return= appended (or &return= after its own query)", () => {
    expect(fixHref("c1", { id: "reopen" }, "/c1/expense")).toBe("/c1/accounting/periods?return=%2Fc1%2Fexpense");
    expect(fixHref("c1", { id: "drafts" }, "/c1/sales/new?draft=d")).toBe("/c1/sales/invoices?tab=drafts&return=%2Fc1%2Fsales%2Fnew%3Fdraft%3Dd");
    expect(fixHref("c1", { id: "warehouses" })).toBe("/c1/inventory/warehouses");
  });
  it("a record's page needs the record; the rate is the shell's dialog; the mappings screen", () => {
    expect(fixHref("c1", { id: "itemPrice", recordId: "i9" }, null)).toBe("/c1/inventory/items/i9");
    expect(fixHref("c1", { id: "itemPrice" })).toBeNull();
    // a record fix needs the id the screen gives; with it, the page and the way back (Task 9 fix round 1)
    expect(fixHref("c1", { id: "customer" }, "/c1/sales/quotes/q1")).toBeNull();
    expect(fixHref("c1", { id: "customer", recordId: "u1" }, "/c1/sales/quotes/q1")).toBe("/c1/sales/customers/u1?return=%2Fc1%2Fsales%2Fquotes%2Fq1");
    expect(fixHref("c1", { id: "item", recordId: "i1" }, "/c1/sales/quotes/q1")).toBe("/c1/inventory/items/i1?return=%2Fc1%2Fsales%2Fquotes%2Fq1");
    expect(fixHref("c1", { id: "rate" }, "/c1/sales/new")).toBe("");
    // C28: the mappings screen exists since nav round N4 (it was "no page yet", null, before)
    expect(fixHref("c1", { id: "mappings" }, "/c1/sales/new")).toBe("/c1/accounting/mappings?return=%2Fc1%2Fsales%2Fnew");
  });
  it("a target that offers no way back gets no ?return=", () => {
    expect(fixHref("c1", { id: "newSale" }, "/c1/sales/collect")).toBe("/c1/sales/new");
  });

  /**
   * Review N3 I-3: every target that receives `?return=` offers the way back (ReturnBanner / WithReturn, or the page's own `return`
   * handling). The page files of each fix are read; a new fix needs its page here, or `back: false`.
   */
  const APP = join(ROOT, "src/app/(app)/[companyId]");
  const PAGES: Partial<Record<FixId, string[]>> = {
    reopen: ["accounting/periods/page.tsx"], periods: ["accounting/periods/page.tsx"], cash: ["accounting/cash/page.tsx"],
    accounts: ["accounting/accounts/page.tsx"], taxes: ["accounting/taxes/page.tsx"], warehouses: ["inventory/warehouses/page.tsx"], warehouseStopped: ["inventory/warehouses/page.tsx"],
    reasons: ["settings/inventory/page.tsx"], roles: ["settings/inventory/page.tsx"], priceLists: ["inventory/price-lists/page.tsx"],
    itemPrice: ["inventory/items/[id]/page.tsx"],
    // the new voucher and, after saving, its own page (VoucherEditor carries `return` there)
    stockIn: ["inventory/voucher-page-new.tsx", "inventory/voucher-page-doc.tsx"], stockCount: ["inventory/counts/new/page.tsx", "inventory/counts/[id]/page.tsx"],
    stockOpening: ["inventory/opening/page.tsx"], negativeStock: ["inventory/reports/[report]/page.tsx"], posReview: ["sales/pos-review/page.tsx"],
    terminals: ["settings/terminals/page.tsx"], posPin: ["settings/pos-pin/page.tsx"], drafts: ["sales/invoices/page.tsx"],
    items: ["inventory/items/new/page.tsx"], receipts: ["sales/receipts/page.tsx"],
    mappings: ["accounting/mappings/page.tsx"], branches: ["settings/branches/page.tsx"], customers: ["sales/customers/page.tsx"],
    customer: ["sales/customers/[id]/page.tsx"], item: ["inventory/items/[id]/page.tsx"],
    subscription: ["settings/subscription/page.tsx"], members: ["settings/members/page.tsx"],
    supplier: ["purchases/suppliers/[id]/page.tsx"], suppliers: ["purchases/suppliers/page.tsx"],
    employee: ["hr/employees/[id]/page.tsx"], hrSettings: ["hr/settings/page.tsx"],
  };
  for (const id of Object.keys(FIXES) as FixId[]) {
    const f = FIXES[id] as { to: string | null; back?: false };
    if (f.to === "" || f.to === null || f.back === false) continue;
    it(`${id} → its page offers the way back`, () => {
      const files = PAGES[id];
      expect(files, `${id} has no page listed`).toBeDefined();
      for (const file of files ?? []) expect(readFileSync(join(APP, file), "utf8")).toMatch(/ReturnBanner|WithReturn|safeReturnPath/);
    });
  }
});

describe("who may follow the link (the shell's flags; the page and the RPC decide)", () => {
  it("each fix asks for its page's flags", () => {
    expect(canFix({ can: { rates: true } }, "rate")).toBe(true);
    expect(canFix({ can: {} }, "rate")).toBe(false);
    expect(canFix({ can: { accounts: true } }, "cash")).toBe(true);
    expect(canFix({ can: { settings: true } }, "warehouses")).toBe(true);
    expect(canFix({ can: { settings: true, accountingSettings: false } }, "reasons")).toBe(false);
    expect(canFix({ can: { accountingSettings: true } }, "reasons")).toBe(true);
    expect(canFix({ can: { pricesManage: true } }, "itemPrice")).toBe(true);
    expect(canFix({ can: { posSyncResolve: false } }, "posReview")).toBe(false);
    expect(canFix({ can: { terminals: true } }, "terminals")).toBe(true);
    expect(canFix({ can: { stockVoucher: true } }, "stockIn")).toBe(true);
    expect(canFix({ can: { stockOpening: true } }, "stockOpening")).toBe(false);
    expect(canFix({ can: { stockOpening: true, costView: true } }, "stockOpening")).toBe(true);
  });
  it("«فاتورة جديدة» needs both create and post, as the sale form (review N3 m-8)", () => {
    expect(canFix({ can: { salesPost: true } }, "newSale")).toBe(false);
    expect(canFix({ can: { salesPost: true, salesCreate: true } }, "newSale")).toBe(true);
  });
});

describe("the empty catalogue of the sale form (final review S4)", () => {
  it("«أضف صنفاً» goes to the new-item page with the way back; only for those who manage items, the rest are told who", () => {
    expect(fixHref("c1", { id: "items" }, "/c1/sales/new")).toBe("/c1/inventory/items/new?return=%2Fc1%2Fsales%2Fnew");
    expect(canFix({ can: { itemsManage: true } }, "items")).toBe(true);
    expect(canFix({ can: { inventory: true, salesCreate: true } }, "items")).toBe(false);
    for (const cat of [ar, en]) expect(has(cat, "fix.items.who")).toBe(true);
  });
  it("the items «who» copy names only the owner (the sole default holder of inventory.items.manage), never the storekeeper (final review F1)", () => {
    const get = (cat: unknown, p: string) => p.split(".").reduce<unknown>((o, k) => (o as Record<string, unknown>)[k], cat) as string;
    for (const k of ["fix.items.who", "fix.item.who"]) {
      expect(get(ar, k)).toContain("المالك افتراضياً");
      expect(get(ar, k)).not.toContain("أمين المخزن");
      expect(get(en, k)).toContain("the owner by default");
      expect(get(en, k)).not.toMatch(/storekeeper/i);
    }
  });
  it("the saved item's page keeps the return, so the sale form comes back with its lines", async () => {
    const { carryReturn } = await import("../carry-return");
    expect(carryReturn("/c1/inventory/items/i1?saved=1", "?return=%2Fc1%2Fsales%2Fnew"))
      .toBe("/c1/inventory/items/i1?saved=1&return=%2Fc1%2Fsales%2Fnew");
  });
});

describe("a receipt settles the debt (final review S2): IN_USE has_settlements for a customer debit", () => {
  const refusal = fail("IN_USE", { reason: "has_settlements", document_type: "customer_debit" });
  it("the refusal has its own fix and sentence in both languages; the invoices' own has_settlements is not taken for it", async () => {
    const { errorMessage } = await import("@/lib/actions/error-message");
    expect(fixOf(refusal)?.id).toBe("receipts");
    expect(fixOf(fail("IN_USE", { reason: "has_settlements" }))).toBeNull();
    for (const cat of [ar, en]) {
      const tr = Object.assign((k: string) => k.split(".").reduce<unknown>((o, x) => (o as Record<string, unknown> | undefined)?.[x], cat.errors) as string,
        { has: (k: string) => has(cat.errors, k) });
      expect(errorMessage(tr, refusal)).toBe(cat.errors.inUse.customer_debit.has_settlements);
      expect(errorMessage(tr, fail("IN_USE", { reason: "has_settlements" }))).toBe(cat.errors.IN_USE);
    }
    expect(ar.errors.inUse.customer_debit.has_settlements).toContain("الإيصال");
  });
  it("the receipts list is for members who may collect; the others are told who", () => {
    expect(fixHref("c1", { id: "receipts" }, "/c1/accounting/journals/j1")).toBe("/c1/sales/receipts?return=%2Fc1%2Faccounting%2Fjournals%2Fj1");
    expect(canFix({ can: { receiptPost: true } }, "receipts")).toBe(true);
    expect(canFix({ can: {} }, "receipts")).toBe(false);
  });
  it("the server raises exactly this detail (migration 20270113000014)", () => {
    expect(SQL).toContain("'reason', 'has_settlements', 'document_type', 'customer_debit'");
  });
});

describe("the way back survives a page that moves on (review N3 I-3)", () => {
  it("a new voucher's own page keeps the return of the page that was opened", async () => {
    const { carryReturn } = await import("../carry-return");
    expect(carryReturn("/c1/inventory/receipt-vouchers/v1?branch=b", "?branch=b&return=%2Fc1%2Fsales%2Fnew%3Fdraft%3Dd"))
      .toBe("/c1/inventory/receipt-vouchers/v1?branch=b&return=%2Fc1%2Fsales%2Fnew%3Fdraft%3Dd");
    expect(carryReturn("/c1/inventory/counts/k1", "")).toBe("/c1/inventory/counts/k1");
  });
});
