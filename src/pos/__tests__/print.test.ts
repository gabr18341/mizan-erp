import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { createPosClient } from "../client-service";
import { a4 } from "../print/a4";
import { escapeHtml, money, qty } from "../print/receipt-core";
import type { ReceiptData } from "../print/receipt-core";
import { receipt58 } from "../print/receipt58";
import { receipt80 } from "../print/receipt80";
import { freshDb, IDS, ITEMS } from "./fixtures";

const LABELS = {
  invoice: "فاتورة", date: "التاريخ", cashier: "الكاشير", customer: "العميل", qty: "الكمية", price: "السعر", total: "الإجمالي",
  subtotal: "المجموع", discount: "الخصم", tax: "الضريبة", change: "الباقي", scan: "امسح لعرض الفاتورة", thanks: "شكراً لزيارتكم",
  currency: "ج.س", methods: { cash: "نقداً", bank: "بنكك", credit: "آجل", cash_usd: "نقداً بالدولار" },
};

async function data(): Promise<ReceiptData> {
  const db = await freshDb();
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: () => new Date("2026-12-06T09:00:00Z") });
  await pos.openShift("0"); // every invoice carries its shift
  await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
  await pos.addByBarcode(ITEMS.taxed.units[0].barcodes[0]);
  const invoice = await pos.checkout([{ method: "cash", amount: "10000", currency: "SDG" }]);
  return {
    invoice, company: "بقالة <الأمل>", branch: { name: "الرئيسي", address: "الخرطوم", phone: null }, cashier: "كاشير", customer: null,
    names: { [ITEMS.a.units[0].id]: "سكر", [ITEMS.taxed.units[0].id]: "عصير" }, shareUrl: `https://mizan.test/share/${invoice.share_token}`,
    printedAt: "06/12/2026 11:00", labels: LABELS, lang: "ar",
  };
}

describe("receipts", () => {
  it("formats money and quantities with Latin digits", () => {
    expect([money("12345.5"), money("0.00"), money("-3"), qty("1.250"), qty("2.000"), qty("3")]).toEqual(["12,345.50", "0.00", "-3.00", "1.25", "2", "3"]);
    expect(escapeHtml(`<a href="x">&'`)).toBe("&lt;a href=&quot;x&quot;&gt;&amp;&#39;");
  });

  it("an 80 mm receipt carries the number, lines, totals, payments, change and a QR code of the public link", async () => {
    const d = await data();
    const html = receipt80(d);
    expect(html).toContain("@page { size: 80mm auto");
    expect(html).toContain("MAIN1-000001");
    expect(html).toContain("سكر");
    expect(html).toContain("6,150.00"); // 5000 + 1150
    expect(html).toContain("150.00"); // the inclusive tax
    expect(html).toContain("3,850.00"); // the change of 10000
    expect(html).toContain("<svg");
    expect(html).toContain("بقالة &lt;الأمل&gt;"); // escaped
    expect(html).not.toMatch(/cost/i);
  });

  it("58 mm and A4 use their own page size; no QR without a link", async () => {
    const d = await data();
    expect(receipt58(d)).toContain("@page { size: 58mm auto");
    expect(a4(d)).toContain("@page { size: A4");
    expect(receipt80({ ...d, shareUrl: null })).not.toContain("<svg");
  });
});
