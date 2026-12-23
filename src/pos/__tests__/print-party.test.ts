import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { createPosClient } from "../client-service";
import { customerLegal } from "../local-repository";
import { a4 } from "../print/a4";
import { receiptCustomerIdentity } from "../print/receipt-core";
import type { ReceiptData } from "../print/receipt-core";
import { receipt58 } from "../print/receipt58";
import { receipt80 } from "../print/receipt80";
import { freshDb, IDS, ITEMS } from "./fixtures";

// Mizan missing fields M7 (migration 20270121000007): the buyer's tax number and commercial registration on the POS receipt (58 / 80 mm)
// and the POS A4 invoice. The device keeps them on its local invoice at the sale, from its customer cache (pos_bootstrap / pos_delta carry
// them since M5), and prints from it (print-party-at-sale.test.ts); the server keeps its own snapshot of the customer at the upload. Never a
// national ID (the server never sends it to a till).

const LABELS = {
  invoice: "فاتورة", date: "التاريخ", cashier: "الكاشير", customer: "العميل", qty: "الكمية", price: "السعر", total: "الإجمالي",
  subtotal: "المجموع", discount: "الخصم", tax: "الضريبة", change: "الباقي", scan: "امسح لعرض الفاتورة", thanks: "شكراً لزيارتكم",
  currency: "ج.س", methods: { cash: "نقداً", bank: "بنكك", credit: "آجل", cash_usd: "نقداً بالدولار" },
  taxNumber: "الرقم الضريبي", commercialRegistration: "السجل التجاري",
};

async function data(over: Partial<ReceiptData> = {}): Promise<ReceiptData> {
  const db = await freshDb();
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: () => new Date("2026-12-06T09:00:00Z") });
  await pos.openShift("0");
  await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
  const invoice = await pos.checkout([{ method: "cash", amount: "10000", currency: "SDG" }]);
  return {
    invoice, company: "بقالة الأمل", branch: { name: "الرئيسي", address: null, phone: null }, cashier: "كاشير", customer: "شركة النيل",
    names: { [ITEMS.a.units[0].id]: "سكر" }, shareUrl: null, printedAt: "06/12/2026 11:00", labels: LABELS, lang: "ar", ...over,
  };
}

describe("receiptCustomerIdentity: the cached customer as a receipt prints him", () => {
  it("takes the tax number and the registration of a customer cached since M5", () => {
    expect(receiptCustomerIdentity(customerLegal({ customer_type: "company", tax_number: "300-111", commercial_registration: "CR-77" })))
      .toEqual({ taxNumber: "300-111", commercialRegistration: "CR-77" });
  });
  it("an older cache, nulls, blanks and wrong types: null (nothing printed), never a throw", () => {
    for (const v of [null, undefined, {}, { taxNumber: null, commercialRegistration: null }, { taxNumber: " ", commercialRegistration: 5 }, "x", []]) {
      expect(receiptCustomerIdentity(v as never)).toBeNull();
    }
  });
  it("a cached value is not trusted: bidi overrides dropped, line breaks a space, capped at the server's lengths", () => {
    expect(receiptCustomerIdentity({ taxNumber: "\u202E300\n111", commercialRegistration: "x".repeat(90) }))
      .toEqual({ taxNumber: "300 111", commercialRegistration: "x".repeat(60) });
  });
});

describe("the buyer's identity on the receipt and the A4 invoice", () => {
  it("with no customer identity the 58 mm, 80 mm and A4 documents are exactly as before (absent, null, or nothing set)", async () => {
    const d = await data();
    for (const print of [receipt58, receipt80, a4]) {
      const before = print(d);
      expect(print({ ...d, customerIdentity: null })).toBe(before);
      expect(print({ ...d, customerIdentity: { taxNumber: null, commercialRegistration: null } })).toBe(before);
      expect(before).not.toContain("الرقم الضريبي");
    }
  });

  it("prints the customer's tax number and registration, labelled, under his name", async () => {
    const d = await data({ customerIdentity: { taxNumber: "300-111", commercialRegistration: "CR-77" } });
    for (const html of [receipt58(d), receipt80(d)]) {
      expect(html).toContain('<tr><td>العميل</td><td class="n">شركة النيل</td></tr><tr><td>الرقم الضريبي</td><td class="n"><bdi>300-111</bdi></td></tr>'
        + '<tr><td>السجل التجاري</td><td class="n"><bdi>CR-77</bdi></td></tr>');
    }
    expect(a4(d)).toContain("<section><h3>العميل</h3><dl><dt>العميل</dt><dd><bdi>شركة النيل</bdi></dd><dt>الرقم الضريبي</dt><dd><bdi>300-111</bdi></dd><dt>السجل التجاري</dt><dd><bdi>CR-77</bdi></dd></dl></section>");
    expect(a4(d)).toMatch(/<section><h3>فاتورة<\/h3><dl><dt>التاريخ<\/dt><dd><bdi>[^<]+<\/bdi><\/dd><dt>الكاشير<\/dt><dd><bdi>كاشير<\/bdi><\/dd><\/dl><\/section>/);
  });

  it("prints only what is set", async () => {
    const d = await data({ customerIdentity: { taxNumber: null, commercialRegistration: "CR-77" } });
    expect(receipt80(d)).toContain("السجل التجاري");
    expect(receipt80(d)).not.toContain("الرقم الضريبي");
    expect(a4(d)).not.toContain("الرقم الضريبي");
  });

  it("a cash sale (no customer printed) prints no customer identity either", async () => {
    const d = await data({ customer: null, customerIdentity: { taxNumber: "300-111", commercialRegistration: "CR-77" } });
    for (const html of [receipt58(d), receipt80(d), a4(d)]) expect(html).not.toContain("300-111");
  });

  it("escapes what it prints", async () => {
    const d = await data({ customerIdentity: { taxNumber: "<b>1</b>", commercialRegistration: "\"&'" } });
    for (const html of [receipt80(d), a4(d)]) {
      expect(html).toContain("&lt;b&gt;1&lt;/b&gt;");
      expect(html).toContain("&quot;&amp;&#39;");
      expect(html).not.toContain("<b>1</b>");
    }
  });
});
