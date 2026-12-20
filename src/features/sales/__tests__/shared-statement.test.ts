import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import type { SharedStatement } from "@/types/share";
import { STATEMENT_SOURCES, statementSource, statementViewModel } from "../components/shared-statement";

const doc = (over: Partial<SharedStatement["document"]> = {}): SharedStatement => ({
  type: "customer_statement",
  company: { name: "بقالة النيل" },
  branch: null,
  customer: { name: "محمد أحمد" },
  document: {
    as_of: "2027-02-10", from: "2026-11-12", to: "2027-02-10", currency: "SDG",
    opening_balance: 0, closing_balance: 7500.5, debit_total: 10000, credit_total: 2499.5, truncated: false, branch_scoped: false, ...over,
  },
  lines: [
    { date: "2027-01-05", source_type: "sales_invoice", number: "JE-000001", debit: 10000, credit: 0, balance: 10000 },
    { date: "2027-01-20", source_type: "voucher", number: "JE-000002", debit: 0, credit: 2499.5, balance: 7500.5 },
  ],
});

describe("the public statement's view model", () => {
  it("is dated as of the day it was frozen, with its period, in dd/mm/yyyy", () => {
    const m = statementViewModel(doc());
    expect(m.asOf).toBe("10/02/2027");
    expect(m.from).toBe("12/11/2026");
    expect(m.to).toBe("10/02/2027");
  });

  it("shows the customer's name and the amounts through the app's money format, a line's side only when it has one", () => {
    const m = statementViewModel(doc());
    expect(m.customer).toBe("محمد أحمد");
    expect(m.closing).toContain("7,500.50");
    expect(m.debitTotal).toContain("10,000");
    expect(m.creditTotal).toContain("2,499.50");
    expect(m.rows).toHaveLength(2);
    expect(m.rows[0]).toMatchObject({ date: "05/01/2027", source: "sales_invoice", number: "JE-000001", credit: null });
    expect(m.rows[0].debit).toContain("10,000");
    expect(m.rows[1]).toMatchObject({ source: "voucher", debit: null });
    expect(m.rows[1].credit).toContain("2,499.50");
  });

  it("keeps a negative balance (a credit on the account) with its sign", () => {
    const m = statementViewModel({ ...doc({ closing_balance: -300 }), lines: [{ date: "2027-01-05", source_type: "sales_return", number: "JE-000009", debit: 0, credit: 300, balance: -300 }] });
    expect(m.closing).toMatch(/-300|300-|−300/);
    expect(m.rows[0].balance).toMatch(/-300|300-|−300/);
  });

  it("carries «cut at 2000 lines» as the link says it", () => {
    expect(statementViewModel(doc()).truncated).toBe(false);
    expect(statementViewModel(doc({ truncated: true })).truncated).toBe(true);
  });

  it("flags a snapshot that says branch_scoped (it cannot be made any more): the page refuses it, so it never shows a partial balance", () => {
    expect(statementViewModel(doc()).branchScoped).toBe(false);
    expect(statementViewModel(doc({ branch_scoped: true })).branchScoped).toBe(true);
    expect(ar.share.statement.partialRefused).toContain("لا يغطي كل حسابك");
    expect(en.share.statement.partialRefused).toBeTruthy();
  });

  it("names an unknown kind of line «قيد», and every kind it names has both languages' words", () => {
    expect(statementSource("something_new")).toBe("other");
    for (const s of STATEMENT_SOURCES) {
      expect(statementSource(s)).toBe(s);
      expect((ar.share.statement.source as Record<string, string>)[s]).toBeTruthy();
      expect((en.share.statement.source as Record<string, string>)[s]).toBeTruthy();
    }
  });

  it("shows nothing the link does not return: a tax number, phone or id that rode along is not in the model", () => {
    const planted = doc();
    (planted.customer as Record<string, unknown>).tax_number = "TAX-PLANTED-123";
    (planted.customer as Record<string, unknown>).phone = "0912345678";
    (planted.customer as Record<string, unknown>).id = "00000000-0000-0000-0000-000000000001";
    (planted.lines[0] as Record<string, unknown>).entry_id = "00000000-0000-0000-0000-000000000002";
    const json = JSON.stringify(statementViewModel(planted));
    for (const leak of ["TAX-PLANTED-123", "0912345678", "00000000-0000"]) expect(json).not.toContain(leak);
  });
});

describe("the public statement's words", () => {
  it("says «كشف حساب حتى», that it is a fixed copy as of the date, ", () => {
    expect(ar.share.statement.title).toBe("كشف حساب حتى");
    expect(ar.share.statement.frozen).toContain("{date}");
    expect(ar.share.statement.frozen).toContain("ليست رصيداً حياً");
    expect(ar.share.statement.asOf).toBe("كما في");
  });

  it("has the same keys in Arabic and English", () => {
    const keys = (o: unknown, p = ""): string[] => Object.entries(o as Record<string, unknown>).flatMap(([k, v]) => (v && typeof v === "object" ? keys(v, `${p}${k}.`) : [`${p}${k}`]));
    expect(keys(en.share.statement).sort()).toEqual(keys(ar.share.statement).sort());
    expect(keys(en.sales.share).sort()).toEqual(keys(ar.sales.share).sort());
  });
});
