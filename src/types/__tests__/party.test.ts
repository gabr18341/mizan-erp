// M7 (migration 20270121000007): the party a document shows - its snapshot first, the live row when it has none.
import { describe, expect, it } from "vitest";
import { hasPartyIdentity, partyShown, partySnapshot } from "../party";

const SNAP = {
  v: 1, kind: "customer", code: "C-0001", name: "شركة النيل", customer_type: "company", tax_number: "300-111", commercial_registration: "CR-77",
  contact_name: "أحمد", phone: "0912345678", email: "buyer@x.test", address: "الخرطوم بحري", is_cash_customer: false,
};
const LIVE = { name: "شركة النيل الجديدة", tax_number: "999-000", commercial_registration: null };

describe("partyShown", () => {
  it("shows the snapshot (as issued) before the live row", () => {
    expect(partyShown(SNAP, LIVE)).toEqual({ name: "شركة النيل", taxNumber: "300-111", commercialRegistration: "CR-77", fromSnapshot: true });
  });

  it("falls back to the live row when the document has no snapshot (a draft, a document of before M7)", () => {
    expect(partyShown(null, LIVE)).toEqual({ name: "شركة النيل الجديدة", taxNumber: "999-000", commercialRegistration: null, fromSnapshot: false });
    expect(partyShown(undefined, LIVE).fromSnapshot).toBe(false);
  });

  it("falls back to the live row for a snapshot it cannot use (not an object, an array, no name)", () => {
    for (const bad of ["شركة", 42, [SNAP], {}, { name: "  " }, { name: 7 }, { tax_number: "1" }]) {
      expect(partyShown(bad, LIVE)).toMatchObject({ name: "شركة النيل الجديدة", fromSnapshot: false });
    }
  });

  it("gives an empty name and no numbers when neither is readable", () => {
    expect(partyShown(null, null)).toEqual({ name: "", taxNumber: null, commercialRegistration: null, fromSnapshot: false });
    expect(partyShown(null, undefined).name).toBe("");
  });

  it("a snapshot's null or blank number is not set (never the live one in its place: the document shows what it was issued with)", () => {
    expect(partyShown({ ...SNAP, tax_number: null, commercial_registration: " " }, LIVE)).toEqual(
      { name: "شركة النيل", taxNumber: null, commercialRegistration: null, fromSnapshot: true });
  });

  it("reads nothing but the name and the two numbers: never a national ID, a bank value, a phone or an e-mail", () => {
    const shown = partyShown({ ...SNAP, national_id: "NID-999", bank_account_no: "123", iban: "SD00" }, LIVE);
    expect(Object.keys(shown).sort()).toEqual(["commercialRegistration", "fromSnapshot", "name", "taxNumber"]);
    expect(JSON.stringify(shown)).not.toMatch(/NID-999|123"|SD00|0912345678|buyer@x\.test/);
    const live = partyShown(null, { ...LIVE, national_id: "NID-1", phone: "0911" } as never);
    expect(JSON.stringify(live)).not.toMatch(/NID-1|0911/);
  });

  it("cleans each value to one line (bidi overrides dropped, control characters and line breaks a space) and caps it", () => {
    expect(partySnapshot({ name: "\u202Eشركة\n النيل\u2066 ", tax_number: "300\t111", commercial_registration: "x".repeat(80) })).toEqual(
      { name: "شركة النيل", taxNumber: "300 111", commercialRegistration: "x".repeat(60) });
    expect(partySnapshot({ name: "ن".repeat(250) })?.name).toHaveLength(200);
    expect(partySnapshot({ name: "a", tax_number: "1".repeat(50) })?.taxNumber).toHaveLength(40);
  });

  it("reads a supplier snapshot the same way", () => {
    expect(partyShown({ v: 1, kind: "supplier", code: "S-1", name: "مورد الخرطوم", tax_number: "300-444", commercial_registration: null }, null))
      .toEqual({ name: "مورد الخرطوم", taxNumber: "300-444", commercialRegistration: null, fromSnapshot: true });
  });
});

describe("partySnapshot of a share answer's party (T7-A3 / T7-A3b, migrations 20270122000002 and 20270122000004)", () => {
  it("a {name}-only party (every link but a sales invoice) gives no numbers: the share views print no tax or registration label", () => {
    const p = partySnapshot({ name: "علي التاجر" });
    expect(p).toEqual({ name: "علي التاجر", taxNumber: null, commercialRegistration: null });
    expect(hasPartyIdentity(p)).toBe(false);
  });

  it("an individual's invoice party gives his numbers when set (T7-A3b)", () => {
    const p = partySnapshot({ name: "علي التاجر", tax_number: "300-222", commercial_registration: null });
    expect(p).toEqual({ name: "علي التاجر", taxNumber: "300-222", commercialRegistration: null });
    expect(hasPartyIdentity(p)).toBe(true);
  });

  it("an invoice party (any customer type) with both numbers null or blank gives no numbers either", () => {
    for (const v of [{ name: "شركة النيل", tax_number: null, commercial_registration: null }, { name: "شركة النيل", tax_number: " ", commercial_registration: "" }]) {
      expect(hasPartyIdentity(partySnapshot(v))).toBe(false);
    }
  });
});

describe("hasPartyIdentity", () => {
  it("is true when a tax number or a registration is set, false otherwise", () => {
    expect(hasPartyIdentity({ taxNumber: "1", commercialRegistration: null })).toBe(true);
    expect(hasPartyIdentity({ taxNumber: null, commercialRegistration: "CR" })).toBe(true);
    for (const v of [null, undefined, {}, { taxNumber: null, commercialRegistration: null }, { taxNumber: " ", commercialRegistration: "" }]) {
      expect(hasPartyIdentity(v)).toBe(false);
    }
  });
});
