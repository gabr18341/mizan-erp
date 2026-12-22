import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { fail, ok } from "@/lib/actions/result";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { reminderMessage, retryMinutes, statementLinkError, statementMessage, withoutLink } from "../components/share-messages";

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

describe("a company's own text with no link to send (T007c)", () => {
  const PAY = "السداد على بنكك 1234567 باسم متجر النيل";
  const send = (template: string, v: Partial<typeof vars> = {}) => reminderMessage({ template, texts: arTexts, vars: { ...vars, ...v }, link: null });

  it("{link} at the end: its label goes with it, the payment details and the overdue figure stay", () => {
    expect(send(`مرحباً {customer_name}، متأخر عليك {overdue} من {total}. ${PAY}. كشف حسابك: {link}`))
      .toBe(`مرحباً محمد أحمد، متأخر عليك 12,000.00 ج.س من 30,000.00 ج.س. ${PAY}.`);
    expect(send(`عليك {total}، كشف حسابك: {link}`)).toBe("عليك 30,000.00 ج.س");
    expect(send(`{customer_name}: فاتورة {number} - {total} - {link}`)).toBe("محمد أحمد: فاتورة INV-000007 - 30,000.00 ج.س");
  });

  it("{link} in the middle: the sentences around it close up", () => {
    expect(send(`عليك {total}. كشف حسابك: {link}. ${PAY}`)).toBe(`عليك 30,000.00 ج.س. ${PAY}`);
    expect(send(`عليك {total}، كشف حسابك: {link}، ${PAY}`)).toBe(`عليك 30,000.00 ج.س، ${PAY}`);
    expect(send(`عليك {total} (كشف حسابك: {link}) ${PAY}`)).toBe(`عليك 30,000.00 ج.س ${PAY}`);
    expect(withoutLink(`كشف حسابك: {link} ${PAY}`)).toBe(PAY);
    expect(send(`Your statement: {link}. You owe {total}`)).toBe("You owe 30,000.00 ج.س");
  });

  it("{link} on its own line: no empty line, and no label left on the line above", () => {
    expect(send(`عليك {total}\n{link}\n${PAY}`)).toBe(`عليك 30,000.00 ج.س\n${PAY}`);
    expect(send(`عليك {total}\nكشف حسابك:\n{link}\n${PAY}`)).toBe(`عليك 30,000.00 ج.س\n${PAY}`);
    expect(send(`عليك {total}\nكشف حسابك:\n\n{link}\n${PAY}`)).toBe(`عليك 30,000.00 ج.س\n${PAY}`);
    expect(send(`عليك {total}\r\n\r\n- كشف حسابك: {link}\r\n\r\n${PAY}`)).toBe(`عليك 30,000.00 ج.س\n\n${PAY}`);
    expect(withoutLink(`{link}\n${PAY}`)).toBe(PAY);
    expect(withoutLink(`${PAY}\n\n{link}`)).toBe(PAY);
  });

  it("no {link} in the text: it goes as it is written", () => {
    expect(send(`عليك {total}.\n\n${PAY}`)).toBe(`عليك 30,000.00 ج.س.\n\n${PAY}`);
  });

  it("WhatsApp's bold, italic and strike marks go with the label they hold, and stay on words that stay", () => {
    for (const label of ["*كشف حسابك: {link}*", "*كشف حسابك:* {link}", "*كشف حسابك*: {link}", "_كشف حسابك:_\n{link}", "~*كشف حسابك:*~ {link}", "كشف حسابك: *{link}*"]) {
      expect(withoutLink(`عليك {total}\n${label}`), label).toBe("عليك {total}");
    }
    expect(withoutLink("*عليك {total}* كشف حسابك: {link}")).toBe("*عليك {total}*");
    expect(withoutLink("*للسداد نقداً:* {link}")).toBe("*للسداد نقداً*");
  });

  it("only a label that speaks of the statement or the link is cut: other words before the colon may say how to pay", () => {
    expect(withoutLink("للسداد بنكك باسم محمد أحمد: {link}")).toBe("للسداد بنكك باسم محمد أحمد");
    expect(withoutLink("السداد باسم محمد وكشف حسابك: {link}")).toBe("السداد باسم محمد");
    expect(withoutLink("السداد نقداً لدى محل النيل في السوق الكبير وكشف حسابك: {link}")).toBe("السداد نقداً لدى محل النيل في السوق الكبير");
    expect(withoutLink("Pay cash at the shop and your statement: {link}")).toBe("Pay cash at the shop");
    expect(withoutLink("هذا كشف حساب محل النيل في السوق الكبير: {link}")).toBe("هذا كشف حساب محل النيل في السوق الكبير");
    expect(withoutLink("شكراً لك {link}")).toBe("شكراً لك");
  });

  it("«اضغط الرابط» goes with the link, before or without a label; the words before it stay when they are no label", () => {
    for (const t of ["للاطلاع على كشف حسابك اضغط الرابط: {link}", "للاطلاع على كشف حسابك اضغط على الرابط التالي:\n{link}", "للتفاصيل: {link}", "اضغط هنا: {link}", "For your statement click the link below: {link}", "Tap here: {link}"]) {
      expect(withoutLink(`عليك {total}.\n${t}`), t).toBe("عليك {total}.");
    }
    // and with no colon
    for (const t of ["للاطلاع على كشف حسابك اضغط الرابط {link}", "اضغط على الرابط\n{link}", "*اضغط الرابط* {link}", "Click here {link}"]) expect(withoutLink(`عليك {total}.\n${t}`), t).toBe("عليك {total}.");
    expect(withoutLink("السداد نقداً في المحل اضغط الرابط {link}")).toBe("السداد نقداً في المحل");
    expect(withoutLink("السداد نقداً في المحل، اضغط الرابط: {link}")).toBe("السداد نقداً في المحل");
    expect(withoutLink("السداد نقداً في المحل اضغط الرابط: {link}")).toBe("السداد نقداً في المحل");
  });

  it("a label that speaks of paying is the company's own words, even with «الرابط» or «كشف» in it", () => {
    expect(withoutLink("رابط الدفع بنكك محمد أحمد: {link}")).toBe("رابط الدفع بنكك محمد أحمد");
    expect(withoutLink("كشف السداد باسم محمد: {link}")).toBe("كشف السداد باسم محمد");
    expect(withoutLink("Payment link, bank of Khartoum link: {link}")).toBe("Payment link, bank of Khartoum link");
  });

  it("backticks around the link or its label go like the brackets", () => {
    for (const t of ["`{link}`", "```{link}```", "كشف حسابك: `{link}`", "`كشف حسابك: {link}`", "`كشف حسابك:` {link}"]) expect(withoutLink(`عليك {total}\n${t}`), t).toBe("عليك {total}");
  });

  it("no digit of any script is ever removed", () => {
    expect(withoutLink("السداد على بنكك رقم ۱۲۳۴۵۶۷: {link}")).toBe("السداد على بنكك رقم ۱۲۳۴۵۶۷");
    const digits = (s: string) => s.match(/\p{N}/gu)?.join("") ?? "";
    for (const n of ["1234567", "١٢٣٤٥٦٧", "۱۲۳۴۵۶۷", "१२३४५६७", "１２３４５６７", "①②"]) {
      for (const text of [`بنكك ${n}: {link}`, `بنكك ${n} وكشف حسابك: {link}`, `*كشف حساب ${n}:*\n\n{link}`, `رابط ${n} statement: {link} ${n}`, `(link ${n}: {link})`, `${n}{link}${n}`, `كشف:\n{link}\n- ${n}`]) {
        expect(digits(withoutLink(text)), text).toBe(digits(text));
      }
    }
  });

  it("every {link} goes; a value that looks like one stays as typed", () => {
    expect(withoutLink("كشف: {link}\nب {total}\nالرابط: {link}")).toBe("ب {total}");
    expect(send("عميلنا {customer_name} {total}. كشف: {link}", { customer_name: "{link}" })).toBe("عميلنا {link} 30,000.00 ج.س.");
  });

  it("a text that names no balance gets it on a line of its own: never a greeting alone", () => {
    expect(send("مرحباً {customer_name}، كشف حسابك: {link}")).toBe("مرحباً محمد أحمد\n30,000.00 ج.س");
  });

  it("a text that is blank once filled is the app's: «{overdue}» with nothing overdue", () => {
    expect(send("{overdue}\n{link}", { overdue: "" })).toBe(reminderMessage({ texts: arTexts, vars: { ...vars, overdue: "" }, link: null }));
    expect(send("{overdue}\n{link}")).toBe("12,000.00 ج.س\n30,000.00 ج.س");
  });

  it("the app's text only when the company has none, or nothing but the link", () => {
    const app = reminderMessage({ texts: arTexts, vars, link: null });
    for (const none of ["", "  ", "{link}", "كشف حسابك: {link}"]) expect(send(none)).toBe(app);
    expect(reminderMessage({ template: null, texts: arTexts, vars, link: null })).toBe(app);
  });

  it("the statement send: a stored text with {link} loses it and its label, with a link (on its own line) and without", () => {
    const texts = { balance: ar.sales.share.statementText, linkLine: ar.sales.share.statementLinkLine };
    const v = { customer_name: "محمد أحمد", total: "7,500.50 ج.س", date: "2027-02-10" };
    const template = `رصيدك {total}. كشف حسابك: {link}\n${PAY}`;
    expect(statementMessage({ template, texts, vars: v, link: null })).toBe(`رصيدك 7,500.50 ج.س.\n${PAY}`);
    expect(statementMessage({ template, texts, vars: v, link: LINK })).toBe(`رصيدك 7,500.50 ج.س.\n${PAY}\nكشف حسابك: ${LINK}`);
    expect(statementMessage({ template: "{link}", texts, vars: v, link: null })).toBe(statementMessage({ texts, vars: v, link: null }));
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
