import { describe, expect, it } from "vitest";
import { codeFitsParent, suggestCode } from "../components/chart-codes";
import { parseOpeningText } from "../components/opening-text";
import { expenseSchema, filtersFromSearch, openingRowSchema, optionalAmount, setExchangeRateSchema, taxSchema } from "../schemas";

const C = "11111111-1111-4111-8111-111111111111";

describe("accounting schemas", () => {
  it("turns Arabic digits and separators into an ASCII rate before the Action (Review Focus 5)", () => {
    for (const typed of ["٢٬٦٥٠", "2,650", "2650", " ٢٦٥٠ "]) {
      const r = setExchangeRateSchema.parse({ companyId: C, rate: typed });
      expect(r.rate).toBe("2650");
    }
    expect(setExchangeRateSchema.parse({ companyId: C, rate: "٢٦٥٠٫٥" }).rate).toBe("2650.5");
  });

  it("refuses zero, negative, malformed and over-scale amounts", () => {
    for (const rate of ["0", "-5", "abc", "2,65", "", "1.123456789"]) {
      expect(setExchangeRateSchema.safeParse({ companyId: C, rate }).success).toBe(false);
    }
    expect(expenseSchema.safeParse({ companyId: C, cashAccountId: C, categoryAccountId: C, amount: "1.12345" }).success).toBe(false);
    expect(expenseSchema.parse({ companyId: C, cashAccountId: C, categoryAccountId: C, amount: "١٢٬٥٠٠" }).amount).toBe("12500");
  });

  it("tax rate is 0..100", () => {
    const base = { companyId: C, nameAr: "ق.م", isInclusive: false, accountOut: null, accountIn: null };
    expect(taxSchema.parse({ ...base, rate: "0" }).rate).toBe("0");
    expect(taxSchema.parse({ ...base, rate: "١٧" }).rate).toBe("17");
    expect(taxSchema.safeParse({ ...base, rate: "100.5" }).success).toBe(false);
  });

  it("code = level: parent code plus one digit", () => {
    expect(codeFitsParent("5223", "522")).toBe(true);
    expect(codeFitsParent("52231", "522")).toBe(false);
    expect(codeFitsParent("5323", "522")).toBe(false);
    expect(codeFitsParent("6", null)).toBe(true);
    expect(codeFitsParent("52a", "52")).toBe(false);
  });

  it("suggests the first free digit and reports a full group", () => {
    expect(suggestCode("522", ["5221", "5222", "5224"])).toBe("5223");
    expect(suggestCode("522", Array.from({ length: 9 }, (_, i) => `522${i + 1}`))).toBeNull();
  });

  it("parses pasted opening rows (tab or comma separated)", () => {
    expect(parseOpeningText("1111\tMAIN\t5000\t\n3111\t\t\t5000\n")).toEqual([
      { accountCode: "1111", branch: "MAIN", debit: "5000", credit: "" },
      { accountCode: "3111", branch: undefined, debit: "", credit: "5000" },
    ]);
    expect(parseOpeningText("1111;;100;")).toEqual([{ accountCode: "1111", branch: undefined, debit: "100", credit: "" }]);
  });

  it("a 0 on the empty side of an opening row / journal line means no amount (final review I1)", () => {
    // pasted "1111<TAB><TAB>5000<TAB>0": the 0 credit is not an error, it is the absent side
    const row = openingRowSchema.parse({ accountCode: "1111", branch: "", debit: "5000", credit: "0" });
    expect(row.debit).toBe("5000");
    expect(row.credit).toBeUndefined();
    for (const zero of ["0", "0.00", "٠", "٠٫٠٠", ""]) {
      expect(optionalAmount(4).parse(zero), zero).toBeUndefined();
    }
    expect(optionalAmount(4).parse("12.5")).toBe("12.5");
    expect(optionalAmount(4).safeParse("-1").success).toBe(false);
    expect(optionalAmount(2).safeParse("1.234").success).toBe(false);
  });

  it("reads report filters from the query string and drops bad values", () => {
    const sp = new URLSearchParams("from=2026-01-01&to=bad&branch=" + C + "&branch=x&by_branch=1&level=3");
    expect(filtersFromSearch(sp)).toEqual({ from: "2026-01-01", byBranch: true, level: 3 });
    expect(filtersFromSearch({ branch: [C], account: C })).toEqual({ branchIds: [C], accountId: C });
  });
});

describe("display helpers", () => {
  it("fmtRate groups digits and drops trailing zeros", async () => {
    const { fmtRate } = await import("../components/format-lite");
    expect(fmtRate("2650.00000000")).toBe("2,650");
    expect(fmtRate("2650.5")).toBe("2,650.5");
    expect(fmtRate("1234567")).toBe("1,234,567");
  });

  it("fmt gives the number part of formatMoney", async () => {
    const { fmt, fmtDate } = await import("../components/format");
    expect(fmt("2650", "merchant")).toBe("2,650");
    expect(fmt(134500, "accountant")).toBe("134,500.00");
    expect(fmtDate("2026-11-30")).toBe("30/11/2026");
  });
});

describe("inter-branch report filters (Task 8b)", () => {
  const B = "22222222-2222-4222-8222-222222222222";
  it("reads as_of and the branch from the query string and sends them as p_filters", async () => {
    const { toRpcFilters } = await import("../service");
    const f = filtersFromSearch(new URLSearchParams(`as_of=2026-11-30&branch=${B}&company=x&format=csv`));
    expect(f).toEqual({ asOf: "2026-11-30", branchIds: [B] });
    expect(toRpcFilters(f)).toEqual({ as_of: "2026-11-30", branch_ids: [B] });
  });

  it("drops a malformed date or branch instead of failing the page", () => {
    expect(filtersFromSearch(new URLSearchParams("as_of=30-11-2026&branch=main"))).toEqual({});
  });

  it("interbranch is a report kind and exports branch / counterparty / owed by / owes columns", async () => {
    const { isReportKind } = await import("@/types/accounting");
    const { reportTable } = await import("../service");
    expect(isReportKind("interbranch")).toBe(true);
    const t = reportTable("interbranch", { rows: [
      { branch_name: "الرئيسي", counterparty_name: "فرع ب", balance: 100, side: "debit" },
      { branch_name: "فرع ب", counterparty_name: "الرئيسي", balance: -100, side: "credit" },
    ] }, "ar");
    expect(t.columns).toEqual(["branch", "counterparty", "owedBy", "owedTo"]);
    expect(t.rows).toEqual([["الرئيسي", "فرع ب", "100", ""], ["فرع ب", "الرئيسي", "", "100"]]);
  });
});

describe("inter-branch fix round 1", () => {
  it("isWholeCompany: only an all-branches member with no narrowing filter, or a filter listing every branch", async () => {
    const { isWholeCompany } = await import("../components/report-scope");
    const branches = [{ id: "a" }, { id: "b" }, { id: "c" }];
    expect(isWholeCompany(true, branches, undefined)).toBe(true);
    expect(isWholeCompany(true, branches, [])).toBe(true);
    expect(isWholeCompany(true, branches, ["a", "b"])).toBe(false); // narrowed filter
    expect(isWholeCompany(true, branches, ["c", "a", "b"])).toBe(true); // all branches listed
    expect(isWholeCompany(false, branches, undefined)).toBe(false); // branch-limited member
    expect(isWholeCompany(false, branches, ["a", "b", "c"])).toBe(false);
    expect(isWholeCompany(true, [], ["a"])).toBe(false);
  });

  it("interbranch export keeps amounts exact (no float math)", async () => {
    const { reportTable } = await import("../service");
    // 9007199254740993.01 cannot be represented as a float (it would read 9007199254740992)
    const t = reportTable("interbranch", { rows: [
      { branch_name: "أ", counterparty_name: "ب", balance: "9007199254740993.01", side: "debit" },
      { branch_name: "ب", counterparty_name: "أ", balance: "-9007199254740993.01", side: "credit" },
      { branch_name: "ج", counterparty_name: "أ", balance: 0.1, side: "debit" },
    ] }, "ar");
    expect(t.rows).toEqual([
      ["أ", "ب", "9007199254740993.01", ""],
      ["ب", "أ", "", "9007199254740993.01"],
      ["ج", "أ", "0.1", ""],
    ]);
  });
});

describe("pickers follow the server rules (final review S2 / I3)", () => {
  it("a merchant expense type is never a system account: 5214 cash wages is offered, payroll 5211 is not", async () => {
    const { merchantExpenseAccounts } = await import("../components/expense-kinds");
    const acc = (code: string, systemKey: string | null) => ({
      id: code, parentId: null, code, nameAr: code, nameEn: null, type: "expense" as const, isGroup: false,
      currency: "SDG" as const, normalBalance: "debit" as const, systemKey, isControl: false, isActive: true, isCashBox: false,
    });
    const list = merchantExpenseAccounts([acc("5211", "salaries_expense"), acc("5212", null), acc("5511", "fx_loss"), acc("5222", null), acc("5214", null)]);
    expect(list.map((a) => a.code)).toEqual(["5222", "5214", "5212"]);
    expect(list.map((a) => a.code)).not.toContain("5211");
    expect((await import("../components/expense-kinds")).EXPENSE_KIND_BY_CODE["5214"]).toBe("salaries");
  });

  it("the accounts of import expenses are offered only to who sees costs, after the rest, wherever they stand (T013 PR 4a)", async () => {
    const { merchantExpenseAccounts } = await import("../components/expense-kinds");
    const acc = (code: string, importBasis: "value" | "quantity" | null = null, isActive = true) => ({
      id: code, parentId: null, code, nameAr: code, nameEn: null, type: "expense" as const, isGroup: false,
      currency: "SDG" as const, normalBalance: "debit" as const, systemKey: null, isControl: false, isActive, importBasis, isCashBox: false,
    });
    const all = [acc("5122", "quantity"), acc("5112"), acc("5121", "value"), acc("5221"), acc("5131", "value"), acc("5123", "value", false), acc("5299", "value")];
    expect(merchantExpenseAccounts(all, true).map((a) => a.code)).toEqual(["5221", "5121", "5122", "5131", "5299"]);
    expect(merchantExpenseAccounts(all, false).map((a) => a.code)).toEqual(["5221"]);
  });

  it("one list of engine-only / opening-blocked keys", async () => {
    const { ENGINE_ONLY_KEYS, OPENING_BLOCKED_KEYS, TAX_ACCOUNT_KEY } = await import("../components/system-keys");
    expect([...ENGINE_ONLY_KEYS].sort()).toEqual(["current_year_earnings", "interbranch"]);
    expect([...OPENING_BLOCKED_KEYS].sort()).toEqual(["current_year_earnings", "interbranch", "opening_balance"]);
    expect(TAX_ACCOUNT_KEY).toEqual({ liability: "tax_output", asset: "tax_input" });
  });
});

describe("openingSchema (one batch)", () => {
  it("takes an import id, batch numbers 1..50 with batch_no <= batch_count, 1..1000 rows", async () => {
    const { openingSchema, undoOpeningSchema } = await import("../schemas");
    const base = { companyId: "11111111-1111-4111-8111-111111111111", importId: "66666666-6666-4666-8666-666666666666",
      batchNo: 1, batchCount: 2, rows: [{ accountCode: "1111", debit: "5" }] };
    expect(openingSchema.safeParse(base).success).toBe(true);
    expect(openingSchema.safeParse({ ...base, batchNo: 3 }).success).toBe(false);
    expect(openingSchema.safeParse({ ...base, batchCount: 51 }).success).toBe(false);
    expect(openingSchema.safeParse({ ...base, importId: "x" }).success).toBe(false);
    expect(openingSchema.safeParse({ ...base, rows: [] }).success).toBe(false);
    expect(undoOpeningSchema.safeParse({ companyId: base.companyId, reason: "" }).success).toBe(false);
    expect(undoOpeningSchema.safeParse({ companyId: base.companyId, reason: "خطأ" }).success).toBe(true);
  });
});
