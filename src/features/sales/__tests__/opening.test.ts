import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { fail, ok } from "@/lib/actions/result";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { amountProblem, errorsOnRows, openingErrorsOf, openingLines, openingTotal, sentRows } from "../opening-model";
import { customerOpeningSchema } from "../schemas";
import { makeSalesService } from "../service";
import type { SalesRepo } from "../repository";

vi.mock("../repository", () => ({ salesRepo: {} }));

// nav round N4 item 1: a customer's opening balance (customer_opening_set / customer_opening_undo, migration 20270113000005).

function tr(ns: Record<string, unknown>): ErrorsTranslator {
  const get = (k: string) => k.split(".").reduce<unknown>((o, p) => (o && typeof o === "object" ? (o as Record<string, unknown>)[p] : undefined), ns);
  const t = ((k: string, v: Record<string, string | number> = {}) => {
    const s = get(k);
    if (typeof s !== "string") throw new Error(`missing ${k}`);
    return s.replace(/\{(\w+)\}/g, (_, n: string) => (n in v ? String(v[n]) : `{${n}}`));
  }) as ErrorsTranslator;
  t.has = (k: string) => typeof get(k) === "string";
  return t;
}
const to = tr(ar.sales.customers.opening.errors);
const te = tr(ar.errors);
const VF = (errors: Record<string, unknown>[]) => fail("VALIDATION_FAILED", { errors });

describe("the lines the form sends", () => {
  it("drops empty rows, keeps the typed sign (O40 is the server's), normalises digits and sums exactly", () => {
    const lines = [{ amount: "١٬٢٠٠٫٥", dueDate: "", reference: " A-1 " }, { amount: "", dueDate: "", reference: "" }, { amount: "-50", dueDate: "2027-02-01", reference: "" }];
    expect(openingLines(lines)).toEqual([{ amount: "1200.5", reference: "A-1" }, { amount: "-50", dueDate: "2027-02-01" }]);
    expect(openingTotal([{ amount: "0.1", dueDate: "", reference: "" }, { amount: "0.2", dueDate: "", reference: "" }])).toBe("0.30");
    expect(openingTotal([{ amount: "x", dueDate: "", reference: "" }])).toBeNull();
  });
  it("the schema lets a negative amount through to the server and refuses text", () => {
    const base = { companyId: crypto.randomUUID(), requestId: crypto.randomUUID(), customerId: crypto.randomUUID() };
    expect(customerOpeningSchema.safeParse({ ...base, lines: [{ amount: "-5" }] }).success).toBe(true);
    expect(customerOpeningSchema.safeParse({ ...base, lines: [{ amount: "abc" }] }).success).toBe(false);
    expect(customerOpeningSchema.safeParse({ ...base, lines: [] }).success).toBe(false);
  });
  it("the payload is the contract's (amounts as JSON numbers, due_date and reference only when given, branch when named)", async () => {
    const openingSet = vi.fn(async () => ok({ id: "o1" }));
    const svc = makeSalesService({ openingSet } as unknown as SalesRepo);
    await svc.setOpening("c1", { requestId: "r1", customerId: "k1", branchId: "b1", lines: [{ amount: "1200.50", dueDate: "2027-03-01", reference: "Q-9" }, { amount: "7" }] });
    expect(openingSet).toHaveBeenCalledWith("c1", { request_id: "r1", customer_id: "k1", branch_id: "b1",
      lines: [{ amount: 1200.5, due_date: "2027-03-01", reference: "Q-9" }, { amount: 7 }] });
  });
});

describe("every refusal of the contract is said, never as a code", () => {
  it("a negative line (O40) is the plain explanation of an advance, under its line", () => {
    const e = openingErrorsOf(to, te, VF([{ line: 2, field: "amount", code: "credit_not_supported" }]));
    expect(e.lines[2].amount).toBe(ar.sales.customers.opening.errors.line.amount.credit_not_supported);
    expect(e.form).toBeNull();
  });
  it("line errors of due date and reference, and the action's own 0-based line errors", () => {
    const e = openingErrorsOf(to, te, VF([{ line: 1, field: "due_date", code: "invalid" }, { line: 1, field: "reference", code: "invalid" }, { field: "lines.2.amount", code: "custom" }]));
    expect(e.lines[1].dueDate).toBe(ar.sales.customers.opening.errors.line.dueDate.invalid);
    expect(e.lines[1].reference).toBe(ar.sales.customers.opening.errors.line.reference.invalid);
    expect(e.lines[3].amount).toBeTruthy();
  });
  it.each([
    ["customer_id", "already_opened"], ["customer_id", "cash_customer"], ["customer_id", "inactive"], ["customer_id", "branch_not_allowed"],
    ["customer_id", "not_found"], ["branch_id", "required"], ["branch_id", "inactive"], ["branch_id", "not_found"], ["lines", "too_many"],
    ["lines", "too_large"], ["request_id", "conflict"], ["opening_id", "not_reversible"], ["period", "year_closed"],
  ])("%s/%s has its own sentence", (field, code) => {
    const e = openingErrorsOf(to, te, VF([{ field, code, max: 200, reason: "collected" }]));
    expect(e.form).toBeTruthy();
    expect(e.form).not.toContain(code);
    expect(e.form).not.toContain("{");
  });
  it("the shared sentences: the dollar rate, no fiscal year, a closed period, the owner, a repeat", () => {
    expect(openingErrorsOf(to, te, VF([{ field: "exchange_rate", code: "missing" }])).form).toBe(ar.errors.form.exchange_rate.missing);
    expect(openingErrorsOf(to, te, VF([{ field: "fiscal_year", code: "no_fiscal_period" }])).form).toBe(ar.errors.form.fiscal_year.no_fiscal_period);
    expect(openingErrorsOf(to, te, fail("PERIOD_CLOSED")).form).toBe(ar.errors.PERIOD_CLOSED);
    expect(openingErrorsOf(to, te, fail("INSUFFICIENT_PERMISSION", { permission: "owner" })).form).toBe(ar.sales.customers.opening.errors.ownerOnly);
    expect(openingErrorsOf(to, te, fail("INSUFFICIENT_PERMISSION", { permission: "accounting.opening" })).form).toBe(ar.sales.customers.opening.errors.noPermission);
    expect(openingErrorsOf(to, te, fail("DUPLICATE", { field: "request_id" })).form).toBe(ar.sales.customers.opening.errors.duplicate);
    expect(openingErrorsOf(to, te, fail("DOCUMENT_NOT_DRAFT", { status: "undone" })).form).toBe(ar.sales.customers.opening.errors.alreadyUndone);
    expect(openingErrorsOf(to, te, VF([{ field: "reason", code: "invalid" }])).reason).toBe(ar.sales.customers.opening.errors.reasonRequired);
  });
});

// ------------------------------------------------------------------ collect: naming debts (N6) and what a receipt settled
import { allocationPlan, cents, debtCap, debtKey, debtKind, lineErrorKey, lineErrorsByKey, startAmount } from "../components/collect-model";
import { onAccountPart } from "../components/receipt-model";
import type { ArAgingItem } from "@/types/sales";

const item = (over: Partial<ArAgingItem>): ArAgingItem => ({ kind: "invoice", invoice_id: "i1", debit_id: null, number: "INV-1", source_type: "sales_invoice",
  entry_number: null, reference: null, doc_date: "2027-01-05", due_date: null, days_past_due: 0, currency: "SDG", original: 1000, open: 1000, owed: 1000, amount: 1000, ...over });

describe("the collect screen's named allocations", () => {
  const inv = item({});
  const opening = item({ kind: "debit", invoice_id: null, debit_id: "l1", number: null, source_type: "customer_opening", open: 500, owed: 300, original: 500 });
  it("an invoice by its id, another debt by its debit_id, each in the order sent; the rest is on account and reconciles", () => {
    const p = allocationPlan([inv, opening], [{ key: debtKey(opening), amount: "300" }, { key: debtKey(inv), amount: "250.5" }], "1000");
    expect(p.allocations).toEqual([{ debitId: "l1", amount: "300" }, { invoiceId: "i1", amount: "250.5" }]);
    expect(p.keys).toEqual(["d:l1", "i:i1"]);
    expect(p.assigned).toBe("550.50");
    expect(p.rest).toBe("449.50");
    expect(p.amount).toBeNull();
  });
  it("a line above what may be allocated, a bad line, and more assigned than the amount are caught before posting", () => {
    const p = allocationPlan([inv, opening], [{ key: "d:l1", amount: "301" }, { key: "i:i1", amount: "0" }], "300");
    expect(p.problems).toEqual({ "d:l1": "exceeds", "i:i1": "invalid" });
    expect(p.amount).toBe("short");
    expect(p.rest).toBeNull();
    expect(allocationPlan([inv], [{ key: "i:i1", amount: "10" }], "").amount).toBe("missing");
  });
  it("a ticked debt starts at what is still owed, within what may be allocated", () => {
    expect(startAmount(opening)).toBe("300");
    expect(startAmount({ owed: 900, open: 400 })).toBe("400");
  });
  it("names the kind of debt", () => {
    expect(debtKind(inv)).toBe("invoice");
    expect(debtKind(opening)).toBe("opening");
    expect(debtKind({ kind: "debit", source_type: "voucher" })).toBe("voucher");
    expect(debtKind({ kind: "debit", source_type: "manual" })).toBe("other");
  });
});

describe("what a receipt settled (its on-account part)", () => {
  it("same currency: amount minus invoices and named debts", () => {
    expect(onAccountPart({ amount: "1000", currency: "SDG", invoices: [{ invoiceId: "i", number: "1", currency: "SDG", amount: "400", ratePay: "1" }],
      debits: [{ debitId: "d", sourceType: "customer_opening", date: null, entryNumber: null, reference: null, currency: "SDG", amount: "250.25", ratePay: "1" }] })).toBe("349.75");
  });
  it("a pound receipt of a dollar customer (S29): dollar invoices at the rate paid", () => {
    expect(onAccountPart({ amount: "265000", currency: "SDG", invoices: [{ invoiceId: "i", number: "1", currency: "USD", amount: "100", ratePay: "2650" }], debits: [] })).toBe("0.00");
  });
  it("an automatic receipt with nothing named is all on account", () => {
    expect(onAccountPart({ amount: "70", currency: "USD", invoices: [], debits: [] })).toBe("70.0000");
  });
});

describe("nav N4a round 1: to the cent (I2), rows (M2), the cap at what is owed (M3) and server line errors (sentKeys)", () => {
  const inv = item({});
  const opening = item({ kind: "debit", invoice_id: null, debit_id: "l1", number: null, source_type: "customer_opening", open: 500, owed: 300, original: 500 });
  it("a line or a receipt amount with more than 2 decimals is refused before posting, in SDG and USD alike; sums reconcile exactly", () => {
    expect(cents("33.335")).toBeNull();
    expect(cents("33.33")).toBe(BigInt(3333));
    const p = allocationPlan([inv], [{ key: "i:i1", amount: "33.335" }], "100");
    expect(p.problems).toEqual({ "i:i1": "invalid" });
    expect(allocationPlan([inv], [{ key: "i:i1", amount: "33.34" }], "100.005").amount).toBe("invalid");
    const q = allocationPlan([item({ currency: "USD" })], [{ key: "i:i1", amount: "33.34" }], "100");
    expect([q.assigned, q.rest]).toEqual(["33.34", "66.66"]);
  });
  it("a debt is capped at what is still owed, within what may be allocated", () => {
    expect(debtCap(opening)).toBe(BigInt(30000));
    expect(allocationPlan([opening], [{ key: "d:l1", amount: "300.01" }], "1000").problems).toEqual({ "d:l1": "exceeds" });
    expect(startAmount(item({ owed: 12.3456, open: 50 }))).toBe("12.34");
  });
  it("the server's allocation line n is shown under the n-th debt sent", () => {
    const sent = ["d:l1", "i:i1"];
    expect(lineErrorKey(sent, 2)).toBe("i:i1");
    expect(lineErrorKey(sent, 3)).toBeUndefined();
    expect(lineErrorsByKey(sent, { 1: "a", 2: "b" })).toEqual({ "d:l1": "a", "i:i1": "b" });
  });
  it("an opening line's error lands on its screen row with blank rows between (M2); amounts to the cent", () => {
    const rows = [{ amount: "1200", dueDate: "", reference: "" }, { amount: "", dueDate: "", reference: "" }, { amount: "-50", dueDate: "", reference: "" }];
    expect(sentRows(rows)).toEqual([0, 2]);
    expect(errorsOnRows({ 2: { amount: "x" } }, sentRows(rows))).toEqual({ 3: { amount: "x" } });
    expect(amountProblem("10.005")).toBe("invalid");
    expect(amountProblem("-50")).toBeNull();
  });
});
