import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { createPosClient } from "../client-service";
import { getMeta, saveDelta } from "../local-repository";
import { a4 } from "../print/a4";
import { companyIdentity, documentCompanyName, identityLines } from "../print/receipt-core";
import type { CompanyIdentity, ReceiptData } from "../print/receipt-core";
import { receipt58 } from "../print/receipt58";
import { receipt80 } from "../print/receipt80";
import type { PosCommon, PosDelta } from "../types";
import { bootstrap, freshDb, IDS, ITEMS } from "./fixtures";

// Mizan missing fields M3 (migration 20270121000003): the company's legal identity on the POS receipt (58 / 80 mm) and the POS A4 invoice,
// from the company object the bootstrap / delta carries and the device keeps for offline printing.

const LABELS = {
  invoice: "فاتورة", date: "التاريخ", cashier: "الكاشير", customer: "العميل", qty: "الكمية", price: "السعر", total: "الإجمالي",
  subtotal: "المجموع", discount: "الخصم", tax: "الضريبة", change: "الباقي", scan: "امسح لعرض الفاتورة", thanks: "شكراً لزيارتكم",
  currency: "ج.س", methods: { cash: "نقداً", bank: "بنكك", credit: "آجل", cash_usd: "نقداً بالدولار" },
  taxNumber: "الرقم الضريبي", commercialRegistration: "السجل التجاري",
};

const SERVER_COMPANY = {
  legal_name: "شركة الأمل للتجارة المحدودة", name_en: "Al Amal Trading Co. Ltd", tax_number: "300123456700003", commercial_registration: "CR-998",
  address: "شارع المك نمر", city: "الخرطوم", country: "السودان", phone: "+249 155 000 111", email: "info@amal.example",
};
const NONE: CompanyIdentity = { legalName: null, nameEn: null, taxNumber: null, commercialRegistration: null, address: null, phone: null };

async function data(over: Partial<ReceiptData> = {}): Promise<ReceiptData> {
  const db = await freshDb();
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: () => new Date("2026-12-06T09:00:00Z") });
  await pos.openShift("0");
  await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
  const invoice = await pos.checkout([{ method: "cash", amount: "10000", currency: "SDG" }]);
  return {
    invoice, company: "بقالة الأمل", branch: { name: "الرئيسي", address: "الخرطوم بحري", phone: "0912000000" }, cashier: "كاشير", customer: null,
    names: { [ITEMS.a.units[0].id]: "سكر" }, shareUrl: `https://mizan.test/share/${invoice.share_token}`,
    printedAt: "06/12/2026 11:00", labels: LABELS, lang: "ar", ...over,
  };
}

describe("companyIdentity: the cached company object as the documents print it", () => {
  it("reads the nine fields the server sends (the address joined with its city and country)", () => {
    expect(companyIdentity({ id: "c", name: "x", ...SERVER_COMPANY })).toEqual({
      legalName: "شركة الأمل للتجارة المحدودة", nameEn: "Al Amal Trading Co. Ltd", taxNumber: "300123456700003", commercialRegistration: "CR-998",
      address: "شارع المك نمر، الخرطوم، السودان", phone: "+249 155 000 111",
    });
    expect(companyIdentity({ address: "Nimir St", city: "Khartoum" }, "en").address).toBe("Nimir St, Khartoum");
    expect(companyIdentity({ city: "الخرطوم" }).address).toBe("الخرطوم");
  });
  it("an older payload or cache (no such keys), nulls, blanks and wrong types: every field null, never a throw", () => {
    const old: PosCommon["company"] = { id: "c", name: "شركة", base_currency: "SDG", timezone: "Africa/Khartoum", logo_path: null, settings: {} };
    expect(companyIdentity(old)).toEqual(NONE);
    for (const v of [undefined, null, 5, "x", [], {}]) expect(companyIdentity(v)).toEqual(NONE);
    expect(companyIdentity({ legal_name: "  ", tax_number: 123, commercial_registration: null, address: {}, phone: ["0912"] })).toEqual(NONE);
  });
  it("a cached value is not trusted: bidi overrides dropped, control characters and line breaks made one space, trimmed, capped", () => {
    const id = companyIdentity({ legal_name: " شركة\n‮الأمل\u0007 ", tax_number: "300\t123⁦", commercial_registration: "x".repeat(80) });
    expect(id.legalName).toBe("شركة الأمل");
    expect(id.taxNumber).toBe("300 123");
    expect(id.commercialRegistration).toBe("x".repeat(60));
  });
});

describe("the receipt and A4 headers", () => {
  it("with no identity the 58 mm, 80 mm and A4 documents are exactly as before (absent, null, or every field null)", async () => {
    const d = await data();
    for (const print of [receipt58, receipt80, a4]) {
      const before = print(d);
      expect(print({ ...d, identity: null })).toBe(before);
      expect(print({ ...d, identity: NONE })).toBe(before);
      expect(print({ ...d, identity: companyIdentity({ id: "c", name: "x", logo_path: null }) })).toBe(before);
      expect(before).toContain("<h1>بقالة الأمل</h1><p>الرئيسي</p>");
      expect(before).not.toContain("الرقم الضريبي");
    }
  });

  it("the legal name prints in place of the name; the tax number and the commercial registration (labelled), the company's address and phone under it; the branch as before", async () => {
    const d = await data({ identity: companyIdentity(SERVER_COMPANY) });
    for (const html of [receipt58(d), receipt80(d)]) {
      expect(html).toContain("<h1>شركة الأمل للتجارة المحدودة</h1>"
        + "<p>الرقم الضريبي: <bdi>300123456700003</bdi></p><p>السجل التجاري: <bdi>CR-998</bdi></p>"
        + "<p><bdi>شارع المك نمر، الخرطوم، السودان</bdi></p><p><bdi>+249 155 000 111</bdi></p>"
        + "<p>الرئيسي</p><p>الخرطوم بحري</p><p>0912000000</p>");
      expect(html).not.toContain("بقالة الأمل"); // the trading name gives way to the legal name
      expect(html).not.toContain("Al Amal Trading Co. Ltd"); // the thermal receipt does not print the English name
      expect(html).not.toContain("info@amal.example"); // nor the email
    }
    const p = a4(d);
    expect(p).toContain("<h1>شركة الأمل للتجارة المحدودة</h1><p><bdi>Al Amal Trading Co. Ltd</bdi></p><p>الرقم الضريبي: <bdi>300123456700003</bdi></p>");
    expect(p).toContain("<p><bdi>+249 155 000 111</bdi></p><p>الرئيسي</p><p>الخرطوم بحري</p><p>0912000000</p>");
  });

  it("only the fields that are set print: a tax number alone adds one line and keeps the company name", async () => {
    const d = await data({ identity: { ...NONE, taxNumber: "300123" } });
    expect(receipt80(d)).toContain("<h1>بقالة الأمل</h1><p>الرقم الضريبي: <bdi>300123</bdi></p><p>الرئيسي</p>");
    expect(a4(d)).toContain("<h1>بقالة الأمل</h1><p>الرقم الضريبي: <bdi>300123</bdi></p><p>الرئيسي</p>");
    // the English name equal to the title is not printed twice
    expect(a4({ ...d, company: "Amal", identity: { ...NONE, nameEn: "Amal" } })).toContain("<h1>Amal</h1><p>الرئيسي</p>");
  });

  it("every value is escaped (the title, the labels and the lines)", async () => {
    const d = await data({
      identity: { legalName: "<b>Amal</b> & \"Co\"", nameEn: "<i>en</i>", taxNumber: "<script>x</script>", commercialRegistration: "1'2", address: "a<b", phone: "0912>" },
      labels: { ...LABELS, taxNumber: "<Tax>" },
    });
    for (const html of [receipt58(d), receipt80(d), a4(d)]) {
      expect(html).toContain("<h1>&lt;b&gt;Amal&lt;/b&gt; &amp; &quot;Co&quot;</h1>");
      expect(html).toContain("<p>&lt;Tax&gt;: <bdi>&lt;script&gt;x&lt;/script&gt;</bdi></p>");
      expect(html).toContain("<bdi>1&#39;2</bdi>");
      expect(html).toContain("<p><bdi>a&lt;b</bdi></p><p><bdi>0912&gt;</bdi></p>");
      expect(html).not.toContain("<script>");
      expect(html).not.toContain("<b>Amal");
    }
    expect(a4(d)).toContain("<p><bdi>&lt;i&gt;en&lt;/i&gt;</bdi></p>");
  });

  it("labels an older caller did not pass: the value prints alone", () => {
    const older: ReceiptData["labels"] = { ...LABELS, taxNumber: undefined, commercialRegistration: undefined };
    expect(identityLines({ identity: { ...NONE, taxNumber: "300", commercialRegistration: "CR" }, labels: older }))
      .toBe("<p><bdi>300</bdi></p><p><bdi>CR</bdi></p>");
    expect(documentCompanyName({ company: "x", identity: undefined })).toBe("x");
  });
});

describe("the device's cache across versions (Review: old and new app, old and new payload)", () => {
  it("a new payload is kept whole in the device's company meta and read back by the receipt", async () => {
    const db = await freshDb({ company: { ...bootstrap().company, ...SERVER_COMPANY } });
    const company = await getMeta<PosCommon["company"]>(db, "company");
    expect(company?.tax_number).toBe("300123456700003");
    // what a device on the older app version reads of it is unchanged: the name, the zone, the logo and the settings it always read
    expect(company).toMatchObject({ id: IDS.company, name: "شركة", timezone: "Africa/Khartoum", logo_path: null, settings: { price_rounding_step: 50 } });
    expect(companyIdentity(company).taxNumber).toBe("300123456700003");
  });

  it("an older payload (or a cache written before M3) has none of the keys: the identity is empty and the receipt prints as before", async () => {
    const db = await freshDb();
    const company = await getMeta<PosCommon["company"]>(db, "company");
    expect(Object.keys(company ?? {}).sort()).toEqual(["base_currency", "id", "logo_path", "name", "settings", "timezone"]);
    expect(companyIdentity(company)).toEqual(NONE);
    const d = await data();
    expect(receipt80({ ...d, identity: companyIdentity(company) })).toBe(receipt80(d));
  });

  it("a delta replaces the company object: a field cleared on the server is cleared on the device", async () => {
    const db = await freshDb({ company: { ...bootstrap().company, ...SERVER_COMPANY } });
    const common: PosCommon = bootstrap();
    const delta: PosDelta = {
      ...common, company: { ...common.company, ...SERVER_COMPANY, tax_number: null }, server_time: "2026-12-06T09:00:00Z",
      items: [], deleted_items: [], customers: [], issues: [],
    };
    await saveDelta(db, delta);
    const company = await getMeta<PosCommon["company"]>(db, "company");
    expect(companyIdentity(company).taxNumber).toBeNull();
    expect(companyIdentity(company).legalName).toBe("شركة الأمل للتجارة المحدودة");
  });
});
