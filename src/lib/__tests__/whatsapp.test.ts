import { describe, expect, it } from "vitest";
import { normalizePhone, normalizeSudanPhone, phoneState, renderTemplate, whatsappLink } from "../whatsapp";

describe("normalizeSudanPhone: a Sudanese mobile number in the international form wa.me needs (249 + 9 digits)", () => {
  it.each([
    ["0912345678", "249912345678"],
    ["+249 91 234 5678", "249912345678"],
    ["249912345678", "249912345678"],
    ["00249912345678", "249912345678"],
    ["912345678", "249912345678"],
    ["0123456789", "249123456789"],
    ["091-234-5678", "249912345678"],
    ["(091) 234 5678", "249912345678"],
    ["٠٩١٢٣٤٥٦٧٨", "249912345678"], // Arabic-Indic digits from a phone keyboard
    ["۰۹۱۲۳۴۵۶۷۸", "249912345678"], // Persian digits
    ["‏0912345678‏", "249912345678"], // RLM around a pasted number
  ])("%s -> %s", (input, out) => {
    expect(normalizeSudanPhone(input)).toBe(out);
  });

  it.each([
    "",
    "   ",
    "091234567", // one digit short
    "09123456789", // one digit long
    "2499123456789",
    "0812345678", // not a mobile prefix
    "+966512345678", // another country
    "091234567a",
    "abc",
  ])("%j -> null (never a guess)", (input) => {
    expect(normalizeSudanPhone(input)).toBeNull();
  });
});

describe("whatsappLink", () => {
  it("opens the customer's chat with the text, encoded", () => {
    expect(whatsappLink("0912345678", "فاتورة INV-1 & الإجمالي 1,000")).toBe(
      `https://wa.me/249912345678?text=${encodeURIComponent("فاتورة INV-1 & الإجمالي 1,000")}`,
    );
  });
  it("no phone at all: WhatsApp asks whom to send it to", () => {
    expect(whatsappLink(null, "hi")).toBe("https://wa.me/?text=hi");
    expect(whatsappLink("  ", "hi")).toBe("https://wa.me/?text=hi");
  });
  it("a phone that is not a Sudanese mobile number: null (the screen asks for a correct one)", () => {
    expect(whatsappLink("12345", "hi")).toBeNull();
  });
});

describe("renderTemplate", () => {
  const vars = { customer_name: "أحمد", number: "INV-MAIN-7", total: "13,000.00 ج.س", link: "https://x.test/share/abc" };
  it("fills the four variables", () => {
    expect(renderTemplate("مرحباً {customer_name}، فاتورتك {number} بمبلغ {total}: {link}", vars)).toBe(
      "مرحباً أحمد، فاتورتك INV-MAIN-7 بمبلغ 13,000.00 ج.س: https://x.test/share/abc",
    );
  });
  it("fills a variable each time it appears", () => {
    expect(renderTemplate("{number} / {number}", vars)).toBe("INV-MAIN-7 / INV-MAIN-7");
  });
  it("leaves an unknown placeholder as written and a missing value empty", () => {
    expect(renderTemplate("{who} {link}", { link: "L" })).toBe("{who} L");
    expect(renderTemplate("a{customer_name}b", {})).toBe("ab");
  });
  it("fills {overdue} (the debt reminder's amount past its date) and leaves it empty when there is none (T7-C)", () => {
    expect(renderTemplate("متأخر {overdue} من {total}", { overdue: "12,000 ج.س", total: "30,000 ج.س" })).toBe("متأخر 12,000 ج.س من 30,000 ج.س");
    expect(renderTemplate("a{overdue}b", {})).toBe("ab");
  });
  it("does not expand a placeholder that a value brings in (one pass)", () => {
    expect(renderTemplate("{customer_name} {link}", { customer_name: "{link}", link: "L" })).toBe("{link} L");
  });
});

describe("phoneState (E4-I8: decide before creating a link)", () => {
  it("no phone, an invalid phone and a good one", async () => {
    const { phoneState } = await import("../whatsapp");
    expect(phoneState(null)).toBe("missing");
    expect(phoneState("  ")).toBe("missing");
    expect(phoneState("12345")).toBe("invalid");
    expect(phoneState("0912345678")).toBe("ok");
  });
});

describe("normalizePhone (nav round N1, review I2): every number wa.me can open", () => {
  it.each([
    ["0912345678", "249912345678"],
    ["+249 0912345678", "249912345678"], // the trunk 0 kept after the country code
    ["00249 091 234 5678", "249912345678"],
    ["+249912345678", "249912345678"],
    ["+971 50 123 4567", "971501234567"],
    ["00966501234567", "966501234567"],
    ["+1 415 555 0100", "14155550100"],
    ["+20 10 1234 5678", "201012345678"],
  ])("%s -> %s", (input, out) => {
    expect(normalizePhone(input)).toBe(out);
    expect(phoneState(input)).toBe("ok");
    expect(whatsappLink(input, "hi")).toBe(`https://wa.me/${out}?text=hi`);
  });
  it.each([
    "971501234567", // no + or 00: no country
    "+249 0583123456", // a Sudanese code that is not a mobile is never passed on as international
    "+2491234",
    "+0583123456", // a country code never starts with 0 (and +0 9… stays the old Sudanese leniency)
    "+1234567", // 7 digits: too short
    "+1234567890123456", // 16 digits: too long
    "12345",
  ])("%j -> null", (input) => {
    expect(normalizePhone(input)).toBeNull();
    expect(phoneState(input)).toBe("invalid");
    expect(whatsappLink(input, "hi")).toBeNull();
  });
  it("a trunk zero in brackets after the country code is dropped (nav N1 re-review N2); a bracketed area code is kept", () => {
    expect(normalizePhone("+44 (0) 20 1234 5678")).toBe("442012345678");
    expect(normalizePhone("0044 (0)20 1234 5678")).toBe("442012345678");
    expect(normalizePhone("+44(0)7911 123456")).toBe("447911123456");
    expect(normalizePhone("+1 (212) 555 0100")).toBe("12125550100");
    expect(normalizePhone("+249 (0) 91 234 5678")).toBe("249912345678");
  });

  it("normalizeSudanPhone takes +249 0… but not the bare 13-digit 2490… (no prefix, no country)", () => {
    expect(normalizeSudanPhone("+2490912345678")).toBe("249912345678");
    expect(normalizeSudanPhone("2490912345678")).toBeNull();
  });
});

// nav N4a round 1 (review I1, M7): a document's message always carries its link; every {date} is filled in the same pass.
import { renderTemplate as fill, withLinkPlaceholder } from "../whatsapp";
import { describe as d2, expect as e2, it as i2 } from "vitest";
d2("document links and the statement's date", () => {
  i2("a company text without {link} gets it on a line of its own; one with it is kept", () => {
    e2(withLinkPlaceholder("شكراً لتعاملكم  ")).toBe("شكراً لتعاملكم\n{link}");
    e2(withLinkPlaceholder("فاتورتك: {link} شكراً")).toBe("فاتورتك: {link} شكراً");
    e2(fill(withLinkPlaceholder("شكراً {customer_name}"), { customer_name: "سعاد", link: "https://x/share/t" })).toBe("شكراً سعاد\nhttps://x/share/t");
  });
  i2("fills every {date}, never one that came from a name", () => {
    e2(fill("{date} … {date}", { date: "2027-01-31" })).toBe("2027-01-31 … 2027-01-31");
    e2(fill("{customer_name} {date}", { customer_name: "{date}", date: "D" })).toBe("{date} D");
  });
});

// N4a re-review N3: a statement's message always carries its balance
import { withTotalPlaceholder } from "../whatsapp";
d2("the statement's balance", () => {
  i2("a stored statement text without {total} gets it on a line of its own; one with it is kept", () => {
    e2(withTotalPlaceholder("مرحباً {customer_name} ")).toBe("مرحباً {customer_name}\n{total}");
    e2(withTotalPlaceholder("رصيدك {total}")).toBe("رصيدك {total}");
  });
});
