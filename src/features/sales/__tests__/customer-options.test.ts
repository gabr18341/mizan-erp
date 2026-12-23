import { describe, expect, it } from "vitest";
import { filterOptions } from "@/components/ui/search-select-model";
import { customerOptions } from "../components/customer-options";

const CUSTOMERS = [
  { id: "cash", code: "C0", name: "نقدي", phone: null, currency: "SDG" as const, isCash: true },
  { id: "ahmed", code: "C17", name: "أحمد بحري", phone: "0912345678", currency: "SDG" as const, isCash: false },
  { id: "dollar", code: "C18", name: "شركة النيل", phone: null, currency: "USD" as const, isCash: false },
];

describe("customerOptions: customers for a searchable picker", () => {
  it("the cash customer by the screen's word; others by name with the code, a dollar customer marked", () => {
    expect(customerOptions(CUSTOMERS, { cashLabel: "عميل نقدي" })).toEqual([
      { value: "cash", label: "عميل نقدي", keywords: "نقدي" },
      { value: "ahmed", label: "أحمد بحري", hint: "C17", keywords: "0912345678" },
      { value: "dollar", label: "شركة النيل · USD", hint: "C18" },
    ]);
  });

  it("a stopped customer (an old quote's) is tagged; nobody else is", () => {
    const o = customerOptions(CUSTOMERS, { cashLabel: "نقدي", stopped: { id: "ahmed", tag: "موقوف" } });
    expect(o.map((x) => x.label)).toEqual(["نقدي", "أحمد بحري — موقوف", "شركة النيل · USD"]);
    expect(customerOptions(CUSTOMERS, { cashLabel: "نقدي", stopped: { id: null, tag: "موقوف" } })[1].label).toBe("أحمد بحري");
  });

  it("found by a spelling without hamza, by the code and by the phone", () => {
    const o = customerOptions(CUSTOMERS, { cashLabel: "عميل نقدي" });
    expect(filterOptions(o, "احمد").map((x) => x.value)).toEqual(["ahmed"]);
    expect(filterOptions(o, "c18").map((x) => x.value)).toEqual(["dollar"]);
    expect(filterOptions(o, "٠٩١٢٣").map((x) => x.value)).toEqual(["ahmed"]);
  });
  it("T009: found by the second phone, the WhatsApp number (as stored or as written here) and the English name", () => {
    const o = customerOptions([...CUSTOMERS, { ...CUSTOMERS[1], id: "salam", code: "C19", name: "مطعم السلام", phone: "+249911111111", phone2: "+249155443322", whatsapp: "+249999888777", nameEn: "Al Salam Restaurant" }], { cashLabel: "نقدي" });
    for (const q of ["0155443322", "0999888777", "+249999888777", "0911111111", "salam rest"]) expect(filterOptions(o, q).map((x) => x.value), q).toEqual(["salam"]);
  });
});

describe("a number typed or pasted any way into a customer picker (as at the till)", () => {
  const options = customerOptions([{ id: "1", code: "C-1", name: "مطعم السلام", isCash: false, phone: "+249912345678", phone2: "0155443322" }, { id: "2", code: "C-2", name: "بقالة", isCash: false, phone: "+971501234567" }], { cashLabel: "نقدي" });
  const found = (q: string) => filterOptions(options, q).map((o) => o.value);
  it.each([["0912-345-678"], ["(0912) 345 678"], ["00249912345678"], ["+249 0912 345 678"], ["\u202a+249 91 234 5678\u202c"], ["٠٩١٢-٣٤٥-٦٧٨"], ["0155-44-33-22"], ["\u200fالسلام"]])("%j", (q) => expect(found(q)).toEqual(["1"]));
  it("another country's too; and a number nobody has finds nobody", () => {
    expect(found("00971 50-123-4567")).toEqual(["2"]);
    expect(found("0912-345-679")).toEqual([]);
  });
});
