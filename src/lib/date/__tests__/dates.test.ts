import { describe, expect, it } from "vitest";
import { dateProblem, displayToIso, endDay, isoToDisplay, maskDateInput, todayIso } from "../dates";

describe("todayIso: the company's calendar day, not the UTC day", () => {
  const T = "Africa/Khartoum"; // UTC+2
  it.each([
    ["2026-12-03T10:00:00Z", "2026-12-03"],
    ["2026-12-03T21:59:59Z", "2026-12-03"],
    ["2026-12-03T22:00:00Z", "2026-12-04"], // 00:00 in Khartoum: UTC is still the 3rd
    ["2026-12-03T23:30:00Z", "2026-12-04"],
    ["2026-12-31T22:30:00Z", "2027-01-01"],
  ])("%s in Khartoum is %s", (now, day) => {
    expect(todayIso(T, new Date(now))).toBe(day);
  });
  it("another zone (UTC+3) shifts earlier", () => {
    expect(todayIso("Asia/Riyadh", new Date("2026-12-03T21:30:00Z"))).toBe("2026-12-04");
    expect(todayIso("Africa/Khartoum", new Date("2026-12-03T21:30:00Z"))).toBe("2026-12-03");
  });
  it("UTC stays UTC", () => {
    expect(todayIso("UTC", new Date("2026-12-03T23:59:00Z"))).toBe("2026-12-03");
  });
});

describe("isoToDisplay: day/month/year whatever the browser's locale", () => {
  it.each([
    ["2026-12-31", "31/12/2026"],
    ["2026-01-05", "05/01/2026"],
    ["", ""],
    ["junk", ""],
  ])("%j -> %j", (iso, shown) => {
    expect(isoToDisplay(iso)).toBe(shown);
  });
});

describe("displayToIso: what a person types", () => {
  it.each([
    ["31/12/2026", "2026-12-31"],
    ["1/2/2026", "2026-02-01"],
    ["31-12-2026", "2026-12-31"],
    ["31.12.2026", "2026-12-31"],
    ["٣١/١٢/٢٠٢٦", "2026-12-31"],
    ["29/02/2028", "2028-02-29"], // a leap day
    ["25122026", "2026-12-25"], // digits only: an iPhone's numeric keypad has no separator (C3-2)
    ["25-12-2026", "2026-12-25"],
    ["25.12.2026", "2026-12-25"],
    [" 25/12/2026 ", "2026-12-25"],
    ["٢٥١٢٢٠٢٦", "2026-12-25"],
    ["۲۵/۱۲/۲۰۲۶", "2026-12-25"], // Persian digits
    ["2026-12-25", "2026-12-25"], // an ISO date pasted from elsewhere
  ])("%j -> %j", (text, iso) => {
    expect(displayToIso(text)).toBe(iso);
  });
  it.each(["31/02/2026", "32/01/2026", "29/02/2027", "12/13/2026", "5/6", "abc", "", "1/1/26", "2512202", "251220261", "295/12/2026", "00/01/2026", "25/12/0000"])("%j is not a date", (text) => {
    expect(displayToIso(text)).toBeNull();
  });
});

// C3-2: what the field shows while the person types. Separators are inserted when the next digit arrives (so Backspace is never stuck
// on a "/"), a typed separator after one digit pads it ("1/" -> "01/"), and any of / - . or space counts as a separator.
describe("maskDateInput: separators are inserted as the person types", () => {
  it.each([
    ["", ""],
    ["2", "2"],
    ["25", "25"],
    ["251", "25/1"],
    ["2512", "25/12"],
    ["25122", "25/12/2"],
    ["25122026", "25/12/2026"],
    ["251220269", "25/12/20269"], // a ninth digit is kept (and refused), never dropped (m4-3)
    ["295/12/2026", "295/12/2026"], // a digit inserted in the day stays there (refused), it does not push the rest along (m4-3)
    ["25/122026", "25/12/2026"], // typing on after an inserted "/" still flows into the next part
    ["2512/2026", "2512/2026"],
    ["1/2/3/4", "01/02/3/4"],
    ["25/", "25/"], // Backspace from "25/1" leaves "25/", then "25"
    ["25/1", "25/1"],
    ["1/", "01/"],
    ["1/2/", "01/02/"],
    ["1/2/2026", "01/02/2026"],
    ["25-12-2026", "25/12/2026"],
    ["25.12.2026", "25/12/2026"],
    ["25 12 2026", "25/12/2026"],
    ["٢٥١٢٢٠٢٦", "25/12/2026"],
    ["٢٥/١٢/٢٠٢٦", "25/12/2026"],
    ["2026-12-25", "25/12/2026"], // ISO pasted
    ["ab", ""],
    ["2a5", "25"],
    ["25/12/2026", "25/12/2026"], // idempotent
  ])("%j shows %j", (typed, shown) => {
    expect(maskDateInput(typed)).toBe(shown);
  });
});

describe("dateProblem: checked on blur and on submit, never on the first keystroke (the component decides when)", () => {
  it.each([
    ["", {}, null],
    ["", { required: true }, "required"],
    ["25/1", {}, "format"],
    ["2512", {}, "format"],
    ["251220261", {}, "format"], // m4-3
    ["295/12/2026", {}, "format"],
    ["31/02/2026", {}, "notReal"],
    ["25/13/2026", {}, "notReal"],
    ["25/12/2026", {}, null],
    ["30/11/2026", { min: "2026-12-01" }, "min"],
    ["01/12/2026", { min: "2026-12-01" }, null],
    ["01/01/2027", { max: "2026-12-31" }, "max"],
    ["31/12/2026", { max: "2026-12-31" }, null],
  ] as const)("%j %j -> %s", (text, opts, problem) => {
    expect(dateProblem(text, opts)).toBe(problem);
  });
});

describe("endDay: the day a subscription ends in Khartoum", () => {
  it("is not the UTC day", () => { expect([endDay("2027-01-22T21:59:00Z"), endDay("2027-01-22T22:30:00+00:00")]).toEqual(["2027-01-22", "2027-01-23"]); });
});
