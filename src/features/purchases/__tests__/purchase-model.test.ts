import { describe, expect, it } from "vitest";
import {
  allocateByValue, apItemKey, badNumber, priceInPounds, typed, autoAllocations, centsText, checkPlan, fractionToPercent, lineAmounts, oldestFirst, percentToFraction, returnLineShown,
  statementText, sumLines, toBase, unitCostBase, AUTO_DUE, addDays, autoDueDate, dueDateFromDraft, dueDateMode, dueDatePayload, dueDateProblem, dueHint, editDueDate, invoiceDueShown, postedDueDate, shownDueDate,
} from "../purchase-model";
import type { ApItem } from "../purchase-model";

const c = (v: bigint | null | undefined) => (v === null || v === undefined ? null : centsText(v));

describe("the line discount: percent on screen, fraction in the database (carry 4)", () => {
  it("percent to fraction, exactly", () => {
    expect(percentToFraction("12.5")).toBe("0.125");
    expect(percentToFraction("0")).toBe("0");
    expect(percentToFraction("")).toBe("0");
    expect(percentToFraction("99.9999")).toBe("0.999999");
    expect(percentToFraction("3")).toBe("0.03");
    expect(percentToFraction(" 7.25 ")).toBe("0.0725");
  });
  it("refuses what the column cannot hold: 100 and more, five decimals, signs, text", () => {
    for (const bad of ["100", "150", "1.23456", "-5", "abc", "5%", "1,5"]) expect(percentToFraction(bad), bad).toBeNull();
  });
  it("fraction back to percent, the round trip is the identity", () => {
    expect(fractionToPercent("0.125000")).toBe("12.5");
    expect(fractionToPercent(0.03)).toBe("3");
    expect(fractionToPercent("0")).toBe("");
    expect(fractionToPercent(null)).toBe("");
    for (const p of ["0.0001", "1", "12.5", "33.3333", "99.9999"]) expect(fractionToPercent(percentToFraction(p))).toBe(p);
  });
});

describe("line amounts: the server's formula (20270120000004 D)", () => {
  it("gross, discount and net without tax", () => {
    const l = lineAmounts("3", "1000.5", "0.1", null)!;
    expect(c(l.gross)).toBe("3001.50");
    expect(c(l.discount)).toBe("300.15");
    expect(c(l.net)).toBe("2701.35");
    expect(c(l.total)).toBe("2701.35");
  });
  it("rounds half-up at each step (gross first, then the discount)", () => {
    const l = lineAmounts("1", "0.005", "0", null)!; // 0.005 -> 0.01
    expect(c(l.gross)).toBe("0.01");
    const d = lineAmounts("1", "10.05", "0.5", null)!; // 5.025 -> 5.03
    expect(c(d.discount)).toBe("5.03");
    expect(c(d.net)).toBe("5.02");
  });
  it("an exclusive tax is added on the net; an inclusive one is taken out of it", () => {
    const ex = lineAmounts("2", "500", "0", { rate: "17", inclusive: false })!;
    expect([c(ex.net), c(ex.tax), c(ex.total)]).toEqual(["1000.00", "170.00", "1170.00"]);
    const inc = lineAmounts("1", "1170", "0", { rate: "17", inclusive: true })!;
    expect([c(inc.net), c(inc.tax), c(inc.total)]).toEqual(["1000.00", "170.00", "1170.00"]);
  });
  it("is null for what is not a number yet; sums ignore those", () => {
    expect(lineAmounts("", "5", "0", null)).toBeNull();
    expect(lineAmounts("1", "x", "0", null)).toBeNull();
    const s = sumLines([lineAmounts("1", "10", "0", null), null, lineAmounts("2", "5", "0", null)]);
    expect(c(s.total)).toBe("20.00");
  });
});

describe("conversion to pounds", () => {
  it("rounds the product to the cent", () => {
    expect(c(toBase(BigInt(10000), "2600"))).toBe("260000.00"); // 100 USD @ 2600
    expect(c(toBase(BigInt(1), "2600.5"))).toBe("26.01"); // 0.01 x 2600.5 = 26.005 -> 26.01
    expect(toBase(BigInt(1), "x")).toBeNull();
  });
});

describe("the extra costs: by line value, largest remainder (q2, decision F)", () => {
  it("adds up to the total exactly and gives the leftover cents to the largest remainders", () => {
    const shares = allocateByValue([BigInt(100), BigInt(100), BigInt(100)], BigInt(100));
    expect(shares.map(String)).toEqual(["34", "33", "33"]);
    expect(shares.reduce((a, b) => a + b, BigInt(0))).toBe(BigInt(100));
  });
  it("follows the value", () => {
    expect(allocateByValue([BigInt(300), BigInt(100)], BigInt(1000)).map(String)).toEqual(["750", "250"]);
    const odd = allocateByValue([BigInt(1), BigInt(2), BigInt(4)], BigInt(10)); // 1.43 / 2.86 / 5.71
    expect(odd.map(String)).toEqual(["1", "3", "6"]);
  });
  it("nothing to share, or no value: zeros; a line of no value takes nothing", () => {
    expect(allocateByValue([BigInt(5), BigInt(5)], BigInt(0)).map(String)).toEqual(["0", "0"]);
    expect(allocateByValue([BigInt(0), BigInt(0)], BigInt(50)).map(String)).toEqual(["0", "0"]);
    expect(allocateByValue([BigInt(0), BigInt(10)], BigInt(50)).map(String)).toEqual(["0", "50"]);
  });
  it("pin_04: 10 x 10 USD @ 2,600 + 26,000 SDG => 28,600 a unit", () => {
    const net = lineAmounts("10", "10", "0", null)!.net; // 100 USD
    const value = toBase(net, "2600")!;
    const [share] = allocateByValue([value], BigInt(2600000));
    expect(unitCostBase(net, "2600", share, "10")).toBe("28600.000000");
  });
});

describe("a return line after a price credit: the netted amount is shown (carry 5)", () => {
  it("a line that was not netted shows its total, not marked", () => {
    expect(returnLineShown({ qty: 2, unit_cost: 50, line_total: 100 })).toEqual({ amount: "100.00", netted: false });
  });
  it("a netted line shows its stored total, not qty x unit cost", () => {
    // invoice 10 x 100, credit 100, return all 10 => 900 (D2)
    expect(returnLineShown({ qty: 10, unit_cost: 100, line_total: 900 })).toEqual({ amount: "900.00", netted: true });
  });
  it("an exclusive tax on top does not count as netting", () => {
    expect(returnLineShown({ qty: 1, unit_cost: 100, line_total: 117, tax_amount: 17 }).netted).toBe(false);
  });
});

describe("a supplier payment's plan (decision D of 20270120000006)", () => {
  const inv = (id: string, date: string, due: string | null, owed: string, open = owed): ApItem =>
    ({ kind: "invoice", invoice_id: id, credit_id: null, number: id, currency: "SDG", doc_date: date, due_date: due, owed, open });
  const credit = (id: string, date: string, owed: string): ApItem =>
    ({ kind: "credit", invoice_id: null, credit_id: id, number: null, currency: "SDG", doc_date: date, due_date: null, owed, open: owed });

  it("oldest due first, undated last", () => {
    const items = [inv("b", "2026-02-01", "2026-03-01", "10"), credit("o", "2026-01-01", "5"), inv("a", "2026-01-15", "2026-02-15", "10")];
    expect(oldestFirst(items).map(apItemKey)).toEqual(["i:a", "i:b", "c:o"]);
  });
  it("spreads amount + discount over the oldest debts, the rest on account", () => {
    const items = [inv("a", "2026-01-01", "2026-01-31", "100"), inv("b", "2026-01-05", "2026-02-04", "100")];
    const p = autoAllocations(items, "150", "10")!;
    expect(p.allocations).toEqual([
      { documentType: "purchase_invoice", documentId: "a", amount: "100.00" },
      { documentType: "purchase_invoice", documentId: "b", amount: "60.00" },
    ]);
    expect(p.rest).toBe("0.00");
    expect(autoAllocations(items, "250")!.rest).toBe("50.00");
  });
  it("a discount against an opening balance only names the opening (carry 6)", () => {
    const p = autoAllocations([credit("o1", "2025-12-31", "1000")], "900", "100")!;
    expect(p.allocations).toEqual([{ documentType: "supplier_credit", documentId: "o1", amount: "1000.00" }]);
  });
  it("never more than a debt still owes (owed after debits on account, capped by open)", () => {
    const p = autoAllocations([inv("a", "2026-01-01", null, "40", "100")], "100")!;
    expect(p.allocations[0].amount).toBe("40.00");
    expect(p.rest).toBe("60.00");
  });
  it("is null for an amount that is not to the cent", () => {
    expect(autoAllocations([], "1.234")).toBeNull();
  });
  it("checks a hand-made split: exceeding, invalid, the discount uncovered", () => {
    const items = [inv("a", "2026-01-01", null, "100"), inv("b", "2026-01-02", null, "50")];
    const ok = checkPlan(items, [{ key: "i:a", amount: "80" }], "100", "10");
    expect(ok).toEqual({ assigned: "80.00", rest: "30.00", problems: {}, discountUncovered: false });
    const bad = checkPlan(items, [{ key: "i:b", amount: "60" }, { key: "i:a", amount: "x" }], "50", "");
    expect(bad.problems).toEqual({ "i:b": "exceeds", "i:a": "invalid" });
    expect(bad.rest).toBeNull();
    expect(checkPlan(items, [{ key: "i:a", amount: "5" }], "100", "10").discountUncovered).toBe(true);
  });
});

describe("the statement as a WhatsApp text", () => {
  it("one line each, empty lines dropped", () => {
    expect(statementText({ title: "كشف حساب", lines: ["أ", " "], balance: "الرصيد: 5" })).toBe("كشف حساب\nأ\nالرصيد: 5");
  });
});

describe("typed numbers are normalised once (fix round 1, I-2)", () => {
  it("Arabic-Indic digits, the Arabic separators and grouping become plain ASCII; text stays text", () => {
    expect(typed("٢٬٦٥٠")).toBe("2650");
    expect(typed(" ١٢٫٥ ")).toBe("12.5");
    expect(typed("1,500.25")).toBe("1500.25");
    expect(typed("")).toBe("");
    expect(typed("abc")).toBe("abc");
    expect(badNumber("abc")).toBe(true);
    expect(badNumber("")).toBe(false);
    expect(badNumber("٥")).toBe(false);
  });
  it("the percent, the line, the plan and the conversion read them", () => {
    expect(percentToFraction("١٢٫٥")).toBe("0.125");
    expect(c(lineAmounts("١٠", "٣٬٠٠٠", "0", null)!.total)).toBe("30000.00");
    expect(c(toBase(BigInt(100), "٢٦٠٠"))).toBe("2600.00");
    const p = autoAllocations([{ kind: "credit", invoice_id: null, credit_id: "o", number: null, currency: "SDG", doc_date: "2026-01-01", due_date: null, owed: "1000", open: "1000" }], "٩٠٠", "١٠٠")!;
    expect(p.allocations[0].amount).toBe("1000.00");
    expect(checkPlan([], [], "1,000", "").rest).toBe("1000.00");
  });
});

describe("the quick price edit in pounds (fix round 1, I-3)", () => {
  it("a USD price at today's rate; an SDG price as it is", () => {
    expect(priceInPounds("2.5", "USD", "2600")).toBe("6500.00");
    expect(priceInPounds("٥٬٥٠٠", "SDG", null)).toBe("5500.00");
    expect(priceInPounds("3", "USD", null)).toBeNull();
    expect(priceInPounds("x", "SDG", "1")).toBeNull();
  });
});

describe("the due date of a purchase invoice (M2, 20270121000002)", () => {
  it("adds days to a calendar day, across months, years and leap days", () => {
    expect(addDays("2026-12-19", 30)).toBe("2027-01-18");
    expect(addDays("2028-02-28", 1)).toBe("2028-02-29");
    expect(addDays("2027-02-28", 1)).toBe("2027-03-01");
    expect(addDays("2026-03-10", 0)).toBe("2026-03-10");
    expect(addDays("2026-01-05", -10)).toBe("2025-12-26");
    expect(addDays("2026-02-30", 1)).toBeNull();
    expect(addDays("19/12/2026", 1)).toBeNull();
  });
  it("automatic: the invoice date (today without one) + the supplier's terms; no terms = the invoice date (the day the aging counts it due; the post stores none)", () => {
    expect(autoDueDate("2026-12-01", "2026-12-19", 30)).toBe("2026-12-31");
    expect(autoDueDate("", "2026-12-19", 30)).toBe("2027-01-18");
    expect(autoDueDate("2026-12-01", "2026-12-19", null)).toBe("2026-12-01");
    expect(autoDueDate("", "2026-12-19", 0)).toBe("2026-12-19");
  });
  it("shown: the date the person chose, else the automatic one that follows the date and the supplier", () => {
    const auto = { dueDate: "", touched: false };
    expect(shownDueDate(auto, "2026-12-01", "2026-12-19", 30)).toBe("2026-12-31");
    expect(shownDueDate(auto, "2026-12-10", "2026-12-19", 30)).toBe("2027-01-09");
    expect(shownDueDate(auto, "2026-12-10", "2026-12-19", 60)).toBe("2027-02-08");
    const chosen = { dueDate: "2027-01-05", touched: true };
    expect(shownDueDate(chosen, "2026-12-10", "2026-12-19", 60)).toBe("2027-01-05");
  });
  it("an edit: a day chooses it; an empty edit (emptied, or a day still being typed) stays the person's: shown empty, never refilled", () => {
    expect(editDueDate("2027-01-05")).toEqual({ dueDate: "2027-01-05", touched: true });
    expect(editDueDate("")).toEqual({ dueDate: "", touched: true });
    expect(shownDueDate(editDueDate(""), "2026-12-01", "2026-12-19", 30)).toBe("");
    expect(dueDateMode(editDueDate(""))).toBe("empty");
    expect(dueDateMode(editDueDate("2027-01-05"))).toBe("chosen");
    expect(dueDateMode(AUTO_DUE)).toBe("auto");
    expect(shownDueDate(AUTO_DUE, "2026-12-01", "2026-12-19", 30)).toBe("2026-12-31");
  });
  it("the draft it starts from: a stored date is a chosen one; none (null) is automatic", () => {
    expect(dueDateFromDraft("2027-01-05")).toEqual({ dueDate: "2027-01-05", touched: true });
    expect(dueDateFromDraft(null)).toEqual(AUTO_DUE);
    expect(dueDateFromDraft(undefined)).toEqual(AUTO_DUE);
  });
  it("the payload: the chosen date, else null (automatic: the server resolves it at post and keeps it when the date or supplier changes)", () => {
    expect(dueDatePayload({ dueDate: "2027-01-05", touched: true })).toBe("2027-01-05");
    expect(dueDatePayload({ dueDate: "", touched: false })).toBeNull();
    expect(dueDatePayload({ dueDate: "2027-01-05", touched: false })).toBeNull();
    expect(dueDatePayload(editDueDate(""))).toBeNull();
  });
  it("the read-only screens (review findings 1 and 2): a stored date; a draft's effective automatic date; a posted invoice without one is due on its date", () => {
    const inv = (x: object) => ({ status: "draft" as const, number: null, dueDate: null, invoiceDate: null, ...x });
    // a stored date, whatever the status
    expect(invoiceDueShown(inv({ dueDate: "2027-01-05" }), 30, "2026-12-19")).toEqual({ date: "2027-01-05", auto: false });
    expect(invoiceDueShown(inv({ status: "posted", number: "P-1", invoiceDate: "2026-12-01", dueDate: "2026-12-31" }), null, "2026-12-19"))
      .toEqual({ date: "2026-12-31", auto: false });
    // an automatic draft: the invoice date (today without one) + the terms, marked automatic
    expect(invoiceDueShown(inv({ invoiceDate: "2026-12-01" }), 30, "2026-12-19")).toEqual({ date: "2026-12-31", auto: true });
    expect(invoiceDueShown(inv({}), 30, "2026-12-19")).toEqual({ date: "2027-01-18", auto: true });
    expect(invoiceDueShown(inv({ invoiceDate: "2026-12-01" }), 0, "2026-12-19")).toEqual({ date: "2026-12-01", auto: true });
    // a draft of a supplier without terms: its invoice date, or today without one (as the form and the server's effective_due_date), automatic
    expect(invoiceDueShown(inv({ invoiceDate: "2026-12-01" }), null, "2026-12-19")).toEqual({ date: "2026-12-01", auto: true });
    expect(invoiceDueShown(inv({}), null, "2026-12-19")).toEqual({ date: "2026-12-19", auto: true });
    expect(invoiceDueShown(inv({}), undefined, "2026-12-19")).toEqual({ date: "2026-12-19", auto: true });
    // posted (or cancelled after its post) without a stored date: what the aging counts (private.supplier_open_items), the invoice date + the
    // supplier's CURRENT terms (none: the invoice date itself)
    expect(invoiceDueShown(inv({ status: "posted", number: "P-2", invoiceDate: "2026-12-01" }), 30, "2026-12-19")).toEqual({ date: "2026-12-31", auto: false });
    expect(invoiceDueShown(inv({ status: "posted", number: "P-2", invoiceDate: "2026-12-01" }), 0, "2026-12-19")).toEqual({ date: "2026-12-01", auto: false });
    expect(invoiceDueShown(inv({ status: "posted", number: "P-2", invoiceDate: "2026-12-01" }), null, "2026-12-19")).toEqual({ date: "2026-12-01", auto: false });
    expect(invoiceDueShown(inv({ status: "cancelled", number: "P-3", invoiceDate: "2026-12-02" }), null, "2026-12-19")).toEqual({ date: "2026-12-02", auto: false });
    expect(invoiceDueShown(inv({ status: "cancelled", number: "P-3", invoiceDate: "2026-12-02" }), 30, "2026-12-19")).toEqual({ date: "2027-01-01", auto: false });
    // a stored date wins over the supplier's terms now, whatever they are
    expect(invoiceDueShown(inv({ status: "posted", number: "P-4", invoiceDate: "2026-12-01", dueDate: "2026-12-10" }), 30, "2026-12-19")).toEqual({ date: "2026-12-10", auto: false });
    expect(invoiceDueShown(inv({ status: "posted", number: "P-4", invoiceDate: "2026-12-01", dueDate: "2026-12-10" }), 0, "2026-12-19")).toEqual({ date: "2026-12-10", auto: false });
    // a cancelled draft (never posted): no due date
    expect(invoiceDueShown(inv({ status: "cancelled", invoiceDate: "2026-12-01" }), 30, "2026-12-19")).toEqual({ date: null, auto: false });
  });
  it("the list's due date of an invoice that was posted: stored, else the invoice date + the supplier's current terms (the aging's rule)", () => {
    const r = (x: object) => ({ number: "P-1", dueDate: null, invoiceDate: "2026-12-01", ...x });
    expect(postedDueDate(r({}), 30)).toBe("2026-12-31");
    expect(postedDueDate(r({}), 0)).toBe("2026-12-01");
    expect(postedDueDate(r({}), null)).toBe("2026-12-01");
    expect(postedDueDate(r({}), undefined)).toBe("2026-12-01");
    expect(postedDueDate(r({ dueDate: "2026-12-10" }), 30)).toBe("2026-12-10");
    expect(postedDueDate(r({ dueDate: "2026-12-10" }), null)).toBe("2026-12-10");
    // never posted (a cancelled draft): none
    expect(postedDueDate(r({ number: null }), 30)).toBeNull();
    expect(postedDueDate(r({ number: null, invoiceDate: null }), 30)).toBeNull();
  });
  it("the form's hint (review finding 3): null terms = none; 0 days are terms of 0 days, not \"no terms\"", () => {
    expect(dueHint("chosen", 30)).toBe("chosen");
    expect(dueHint("auto", 30)).toBe("days");
    expect(dueHint("empty", 1)).toBe("days");
    expect(dueHint("auto", 0)).toBe("zero");
    expect(dueHint("auto", null)).toBe("noTerms");
    expect(dueHint("empty", undefined)).toBe("noTerms");
  });
  it("the checks of the server, before anything is sent: a day, not before the invoice date (today without one), at most 3,650 days after", () => {
    expect(dueDateProblem(AUTO_DUE, "2026-12-01", "2026-12-19")).toBeNull();
    expect(dueDateProblem(editDueDate(""), "2026-12-01", "2026-12-19")).toBeNull();
    expect(dueDateProblem({ dueDate: "2026-12-01", touched: true }, "2026-12-01", "2026-12-19")).toBeNull();
    expect(dueDateProblem({ dueDate: "2026-11-30", touched: true }, "2026-12-01", "2026-12-19")).toBe("before");
    expect(dueDateProblem({ dueDate: "2026-12-18", touched: true }, "", "2026-12-19")).toBe("before");
    expect(dueDateProblem({ dueDate: "2036-11-28", touched: true }, "2026-12-01", "2026-12-19")).toBeNull();
    expect(dueDateProblem({ dueDate: "2036-11-29", touched: true }, "2026-12-01", "2026-12-19")).toBe("tooFar");
    expect(dueDateProblem({ dueDate: "2027-02-30", touched: true }, "2026-12-01", "2026-12-19")).toBe("invalid");
    expect(dueDateProblem({ dueDate: "2027-01-05", touched: true }, "not a date", "2026-12-19")).toBeNull();
  });
});
