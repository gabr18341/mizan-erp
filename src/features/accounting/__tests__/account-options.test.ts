import { describe, expect, it } from "vitest";
import { filterOptions, groupOptions } from "@/components/ui/search-select-model";
import { accountName, accountOptions } from "../components/account-options";

const a = (id: string, code: string, nameAr: string, type: "asset" | "liability" | "expense", more: { nameEn?: string; currency?: "SDG" | "USD"; isControl?: boolean } = {}) => ({
  id, code, nameAr, nameEn: more.nameEn ?? null, type, currency: more.currency ?? ("SDG" as const), isControl: more.isControl ?? false,
});
const ACCOUNTS = [
  a("cash", "1111", "الخزينة الرئيسية", "asset", { nameEn: "Main cash" }),
  a("ar", "1141", "العملاء", "asset", { isControl: true }),
  a("usd", "1112", "خزينة الدولار", "asset", { currency: "USD" }),
  a("vat", "2131", "ضريبة المخرجات", "liability"),
  a("rent", "5221", "الإيجارات", "expense"),
];
const typeName = (k: string) => ({ asset: "أصول", liability: "خصوم", expense: "مصروفات" })[k] ?? k;

describe("accountOptions: accounts for a searchable picker", () => {
  it("the name is the label, the number its code, the type its heading", () => {
    expect(accountOptions(ACCOUNTS, { locale: "ar", typeName })[4]).toEqual({ value: "rent", label: "الإيجارات", hint: "5221", group: "مصروفات" });
    expect(groupOptions(accountOptions(ACCOUNTS, { locale: "ar", typeName })).map((g) => g.group)).toEqual(["أصول", "خصوم", "مصروفات"]);
  });

  it("a flat list without typeName", () => {
    expect(accountOptions(ACCOUNTS, { locale: "ar" }).every((o) => o.group === undefined)).toBe(true);
  });

  it("journal lines: a control account is listed, tagged and cannot be chosen; a dollar account says so", () => {
    const o = accountOptions(ACCOUNTS, { locale: "ar", typeName, disableControl: true, controlTag: "حساب رقابي", showCurrency: true });
    expect(o[1]).toMatchObject({ value: "ar", label: "العملاء — حساب رقابي", disabled: true });
    expect(o[2]).toMatchObject({ label: "خزينة الدولار (USD)" });
    expect(o[2].disabled).toBeUndefined();
    // without the flag nothing is disabled (a report filter, a mapping)
    expect(accountOptions(ACCOUNTS, { locale: "ar" }).some((x) => x.disabled)).toBe(false);
  });

  it("found by number, by a spelling without hamza, and by the other language's name", () => {
    const o = accountOptions(ACCOUNTS, { locale: "ar", typeName });
    expect(filterOptions(o, "5221").map((x) => x.value)).toEqual(["rent"]);
    expect(filterOptions(o, "ايجار").map((x) => x.value)).toEqual(["rent"]);
    expect(filterOptions(o, "main").map((x) => x.value)).toEqual(["cash"]);
  });

  it("English page: the English name, falling back to Arabic; the Arabic name stays searchable", () => {
    const o = accountOptions(ACCOUNTS, { locale: "en" });
    expect(o[0]).toEqual({ value: "cash", label: "Main cash", hint: "1111", keywords: "الخزينة الرئيسية" });
    expect(o[3]).toEqual({ value: "vat", label: "ضريبة المخرجات", hint: "2131" });
    expect(accountName(ACCOUNTS[0], "en")).toBe("Main cash");
    expect(accountName(ACCOUNTS[0], "ar")).toBe("الخزينة الرئيسية");
  });
});
