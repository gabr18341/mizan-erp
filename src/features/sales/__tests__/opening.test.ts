import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { fail, ok } from "@/lib/actions/result";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { openingErrorsOf, openingLines, openingTotal } from "../opening-model";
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
    expect(openingTotal([{ amount: "0.1", dueDate: "", reference: "" }, { amount: "0.2", dueDate: "", reference: "" }])).toBe("0.3000");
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
