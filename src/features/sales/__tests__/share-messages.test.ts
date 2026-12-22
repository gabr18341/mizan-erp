import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { fail, ok } from "@/lib/actions/result";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { reminderMessage, retryMinutes, statementLinkError, statementMessage } from "../components/share-messages";

const LINK = "https://example.org/share/abc";
const vars = { customer_name: "محمد أحمد", total: "30,000.00 ج.س", overdue: "12,000.00 ج.س", number: "INV-000007" };
const arTexts = { withOverdue: ar.sales.share.reminderStatementText, balanceOnly: ar.sales.share.reminderBalanceText, noLink: ar.sales.share.reminderNoLink };
const enTexts = { withOverdue: en.sales.share.reminderStatementText, balanceOnly: en.sales.share.reminderBalanceText, noLink: en.sales.share.reminderNoLink };

describe("reminderMessage", () => {
  it("names the overdue amount out of the balance and carries the statement link", () => {
    const text = reminderMessage({ texts: arTexts, vars, link: LINK });
    expect(text).toBe("مرحباً محمد أحمد، نذكّرك بمبلغ 12,000.00 ج.س متأخر السداد من رصيدك 30,000.00 ج.س لدينا. كشف حسابك: https://example.org/share/abc");
  });

  it("names the balance alone, without «{overdue}» or its hole, when nothing is overdue", () => {
    const text = reminderMessage({ texts: arTexts, vars: { ...vars, overdue: "" }, link: LINK });
    expect(text).toContain("30,000.00 ج.س");
    expect(text).toContain(LINK);
    expect(text).not.toContain("متأخر");
    expect(text).not.toMatch(/[{}]/);
    expect(reminderMessage({ texts: arTexts, vars: { ...vars, overdue: "  " }, link: LINK })).not.toContain("متأخر");
  });

  it("reads the same in English", () => {
    const text = reminderMessage({ texts: enTexts, vars, link: LINK });
    expect(text).toContain("12,000.00 ج.س is overdue");
    expect(text).toContain(`Your statement: ${LINK}`);
    expect(text).not.toMatch(/[{}]/);
  });

  it("the company's own text wins; {number} stays the oldest open invoice and {overdue} is filled; a text without {link} still gets it", () => {
    expect(reminderMessage({ template: "{customer_name}: فاتورة {number} - {total} - {link}", texts: arTexts, vars, link: LINK }))
      .toBe(`محمد أحمد: فاتورة INV-000007 - 30,000.00 ج.س - ${LINK}`);
    expect(reminderMessage({ template: "{customer_name} متأخر {overdue}", texts: arTexts, vars, link: LINK })).toBe(`محمد أحمد متأخر 12,000.00 ج.س\n${LINK}`);
    expect(reminderMessage({ template: "{number}", texts: arTexts, vars: { ...vars, number: null }, link: LINK })).toBe(`\n${LINK}`);
  });

  it("with no link at all it is the plain reminder, never a dangling {link}", () => {
    const text = reminderMessage({ texts: arTexts, vars, link: null });
    expect(text).toContain("30,000.00 ج.س");
    expect(text).not.toMatch(/[{}]/);
    expect(text).not.toContain("http");
  });
});

describe("statementMessage", () => {
  const texts = { balance: ar.sales.share.statementText, linkLine: ar.sales.share.statementLinkLine };
  const v = { customer_name: "محمد أحمد", total: "7,500.50 ج.س", date: "2027-02-10" };

  it("the balance as of its date, then the link on its own line", () => {
    expect(statementMessage({ texts, vars: v, link: LINK })).toBe(`مرحباً محمد أحمد، رصيد حسابك لدينا حتى 2027-02-10: 7,500.50 ج.س.\nكشف حسابك: ${LINK}`);
  });

  it("a company text without {total} still carries the balance, with no link too (N3)", () => {
    expect(statementMessage({ template: "{customer_name} رصيدك كما في {date}", texts, vars: v, link: null })).toBe("محمد أحمد رصيدك كما في 2027-02-10\n7,500.50 ج.س");
  });

  it("with no link (a period of his own) the balance alone; a company text is used as it is", () => {
    expect(statementMessage({ texts, vars: v, link: null })).not.toContain("http");
    expect(statementMessage({ template: "{customer_name} {total}", texts, vars: v, link: LINK })).toBe(`محمد أحمد 7,500.50 ج.س\nكشف حسابك: ${LINK}`);
  });
});

// A translator over the real messages with a minimal {name} fill; a plural's argument is read from the values the code passed.
function tr(ns: Record<string, unknown>, seen: Record<string, unknown>[] = []): ErrorsTranslator {
  const get = (k: string) => k.split(".").reduce<unknown>((o, p) => (o && typeof o === "object" ? (o as Record<string, unknown>)[p] : undefined), ns);
  const t = ((k: string, values: Record<string, string | number> = {}) => {
    const s = get(k);
    if (typeof s !== "string") throw new Error(`missing ${k}`);
    seen.push(values);
    return s.replace(/\{minutes, plural,[^]*$/, String(values.minutes ?? "")).replace(/\{(\w+)\}/g, (_, n: string) => String(values[n] ?? `{${n}}`));
  }) as ErrorsTranslator;
  t.has = (k: string) => typeof get(k) === "string";
  return t;
}

describe("statementLinkError: the three answers of share_link_create have their own words, in both languages", () => {
  const seen: Record<string, unknown>[] = [];
  const t = tr(ar.sales.share, seen);
  const te = tr(ar.errors);
  const tEn = tr(en.sales.share);
  const teEn = tr(en.errors);

  it("NOT_FOUND and VALIDATION_FAILED", () => {
    expect(statementLinkError(t, te, fail("NOT_FOUND"))).toBe(ar.sales.share.linkError.NOT_FOUND);
    expect(statementLinkError(t, te, fail("VALIDATION_FAILED", { errors: [{ field: "doc_id", code: "required" }] }))).toBe(ar.sales.share.linkError.VALIDATION_FAILED);
    expect(statementLinkError(tEn, teEn, fail("NOT_FOUND"))).toBe(en.sales.share.linkError.NOT_FOUND);
    expect(statementLinkError(tEn, teEn, fail("VALIDATION_FAILED"))).toBe(en.sales.share.linkError.VALIDATION_FAILED);
  });

  it("RATE_LIMITED names the wait in whole minutes (retry_after is seconds), and never says «0»", () => {
    expect(statementLinkError(t, te, fail("RATE_LIMITED", { retry_after: 61 }))).toContain("2");
    expect(seen.at(-1)).toEqual({ minutes: 2 });
    expect(statementLinkError(t, te, fail("RATE_LIMITED", { retry_after: 5 }))).toContain("1");
    expect(retryMinutes({ retry_after: 600 })).toBe(10);
    expect(retryMinutes({ retry_after: 5 })).toBe(1);
    expect(retryMinutes({ retry_after: 0 })).toBe(10);
    expect(retryMinutes(undefined)).toBe(10);
    expect(statementLinkError(tEn, teEn, fail("RATE_LIMITED", { retry_after: 120 }))).toContain("2");
    expect(ar.sales.share.linkError.RATE_LIMITED).toContain("{minutes");
    expect(en.sales.share.linkError.RATE_LIMITED).toContain("{minutes");
  });

  it("any other code is the shared errors' sentence", () => {
    expect(statementLinkError(t, te, fail("INSUFFICIENT_PERMISSION"))).toBe(ar.errors.INSUFFICIENT_PERMISSION);
    expect(statementLinkError(t, te, fail("NOT_AUTHENTICATED"))).toBe(ar.errors.NOT_AUTHENTICATED);
    expect(statementLinkError(t, te, ok(1))).toBe("");
  });
});
