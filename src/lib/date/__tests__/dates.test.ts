import { describe, expect, it } from "vitest";
import { displayToIso, isoToDisplay, todayIso } from "../dates";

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
  ])("%j -> %j", (text, iso) => {
    expect(displayToIso(text)).toBe(iso);
  });
  it.each(["31/02/2026", "32/01/2026", "29/02/2027", "12/13/2026", "5/6", "abc", "", "2026-12-31", "1/1/26"])("%j is not a date", (text) => {
    expect(displayToIso(text)).toBeNull();
  });
});
