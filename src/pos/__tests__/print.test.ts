import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { createPosClient } from "../client-service";
import { a4 } from "../print/a4";
import { escapeHtml, money, qty, receiptFooter, RECEIPT_FOOTER_MAX } from "../print/receipt-core";
import type { ReceiptData } from "../print/receipt-core";
import { receipt58 } from "../print/receipt58";
import { receipt80 } from "../print/receipt80";
import { zA4Html, zHtml } from "../print/z";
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
    expect(html).toContain("@page { size: 80mm 297mm; margin: 0; }");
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
    expect(receipt58(d)).toContain("@page { size: 58mm 297mm; margin: 0; }");
    expect(a4(d)).toContain("@page { size: A4");
    expect(receipt80({ ...d, shareUrl: null })).not.toContain("<svg");
  });
});

describe("the receipt footer (final review S1)", () => {
  it("prints the company's footer in place of the default thanks line, on 58 and 80 mm", async () => {
    const d = { ...(await data()), footer: "شكراً لزيارتكم – بقالة النيل" };
    for (const html of [receipt80(d), receipt58(d)]) {
      expect(html).toContain('<p class="end">شكراً لزيارتكم – بقالة النيل</p>');
      expect(html).not.toContain(">شكراً لزيارتكم</p>");
    }
  });
  it("with no footer the default line prints, as before", async () => {
    const d = await data();
    expect(receipt80(d)).toContain('<p class="end">شكراً لزيارتكم</p>');
    expect(receipt80({ ...d, footer: null })).toContain('<p class="end">شكراً لزيارتكم</p>');
    expect(receipt80({ ...d, footer: "  " })).toContain('<p class="end">شكراً لزيارتكم</p>');
  });
  it("is plain text: markup is escaped and line breaks are kept", async () => {
    const d = { ...(await data()), footer: "<b>x</b> & \"y\"\nسطر ثانٍ" };
    const html = receipt80(d);
    expect(html).toContain('<p class="end">&lt;b&gt;x&lt;/b&gt; &amp; &quot;y&quot;\nسطر ثانٍ</p>');
    expect(html).toContain("white-space: pre-line");
    expect(html).not.toContain("<b>x</b>");
  });
  it("receiptFooter reads the `receipt` setting the bootstrap delivers: trimmed, CRLF folded, controls and bidi overrides dropped, capped at 300", () => {
    expect(receiptFooter({ width: 58, footer: "  شكراً\r\nمع السلامة  " })).toBe("شكراً\nمع السلامة");
    expect(receiptFooter({ footer: "a\u0007b\u202Ec\u2066d\tz" })).toBe("abcdz");
    expect(receiptFooter({ footer: "x".repeat(RECEIPT_FOOTER_MAX + 50) })).toHaveLength(RECEIPT_FOOTER_MAX);
    expect(receiptFooter({ footer: "😀".repeat(RECEIPT_FOOTER_MAX + 1) })).toBe("😀".repeat(RECEIPT_FOOTER_MAX));
    for (const none of [undefined, null, "58", 58, {}, { width: 80 }, { footer: "" }, { footer: " \n " }, { footer: 5 }]) expect(receiptFooter(none)).toBeNull();
  });
});

describe("the company logo (T004 follow-ups Task 6, Review Focus 2)", () => {
  const LOGO = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==";
  const imgs = (html: string) => [...html.matchAll(/<img\b[^>]*>/g)].map((m) => m[0]);

  it("a valid logo prints at the top of the 58 mm, 80 mm and A4 documents, in grayscale, within the paper's limits", async () => {
    const d = { ...(await data()), logo: LOGO };
    const r58 = receipt58(d);
    const r80 = receipt80(d);
    const pa4 = a4(d);
    for (const html of [r58, r80, pa4]) {
      expect(imgs(html)).toEqual([`<img class="logo" src="${LOGO}" alt="">`]);
      expect(html).toMatch(/\.logo \{[^}]*filter: grayscale\(1\)/);
      expect(html.indexOf("<img")).toBeLessThan(html.indexOf("<h1>")); // above the company's name
    }
    expect(r58).toMatch(/\.logo \{[^}]*max-width: 40mm; max-height: 20mm; width: auto/);
    expect(r80).toMatch(/\.logo \{[^}]*max-width: 56mm; max-height: 20mm; width: auto/);
    expect(pa4).toMatch(/\.logo \{[^}]*max-height: 20mm/);
  });

  it("JPEG and WebP data URLs print too", async () => {
    const d = await data();
    for (const logo of ["data:image/jpeg;base64,/9j/4AAQ", "data:image/webp;base64,UklGRg=="]) {
      expect(imgs(receipt80({ ...d, logo }))).toHaveLength(1);
    }
  });

  it("receipt omits a logo that is not a data:image/(png|jpeg|webp) URL", async () => {
    const d = await data();
    for (const logo of [
      null, undefined, "",
      "https://evil.test/logo.png",
      "javascript:alert(1)",
      "data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=",
      "data:text/html;base64,PHNjcmlwdD4=",
      `${LOGO}" onerror="alert(1)`,
      `${LOGO}\n`,
      "data:image/png,rawbytes",
    ]) {
      for (const html of [receipt58({ ...d, logo }), receipt80({ ...d, logo }), a4({ ...d, logo })]) {
        expect(imgs(html)).toEqual([]);
        expect(html).not.toContain("onerror");
        expect(html).not.toContain("evil.test");
      }
    }
  });
});

describe("Z report logo (owner, 2026-12-11)", () => {
  const LOGO = "data:image/png;base64,iVBORw0KGgo=";
  const rows = [{ term: "الإجمالي", value: "1,000.00" }];
  it("the 80 mm and A4 Z print the logo at the top with the receipt's / A4 invoice's rule, only when it is a safe image", () => {
    const z = zHtml("Z", rows, "ar", LOGO);
    expect(z).toContain(`<body><img class="logo" src="${LOGO}" alt=""><h1>`);
    expect(z).toContain(".logo { display: block; margin: 0 auto 2mm; max-width: 56mm; max-height: 20mm; width: auto; height: auto; filter: grayscale(1); }");
    expect(receipt80Logo()).toContain(".logo { display: block; margin: 0 auto 2mm; max-width: 56mm; max-height: 20mm; width: auto; height: auto; filter: grayscale(1); }");
    const a = zA4Html("Z", "s", rows, "ar", LOGO);
    expect(a).toContain(`<body><img class="logo" src="${LOGO}" alt=""><h1>`);
    expect(a).toContain(".logo { display: block; max-height: 20mm; max-width: 60mm; width: auto; margin-bottom: 2mm; filter: grayscale(1); }");
    for (const bad of ["data:image/svg+xml;base64,PHN2Zz4=", "https://x.test/logo.png", `${LOGO}" onerror="x`]) {
      expect(zHtml("Z", rows, "ar", bad)).not.toContain("<img");
      expect(zA4Html("Z", "s", rows, "ar", bad)).not.toContain("<img");
    }
  });
  it("without a logo the Z documents carry no image and no logo rule; the 80 mm Z differs from before only by its paper (80 x 297 mm) and border-box", () => {
    expect(zHtml("Z", rows, "ar", null)).toBe(zHtml("Z", rows, "ar"));
    expect(zHtml("Z", rows, "ar")).not.toContain(".logo");
    expect(zHtml("Z", rows, "en")).toBe(`<!doctype html><html lang="en" dir="ltr"><head><meta charset="utf-8"><title>Z</title><style>
@page { size: 80mm 297mm; margin: 0; }
body { box-sizing: border-box; margin: 0; padding: 3mm; width: 80mm; font: 12px/1.4 "IBM Plex Sans Arabic", Tahoma, Arial, sans-serif; color: #000; }
h1 { font-size: 15px; text-align: center; margin: 0 0 2mm; }
table { width: 100%; border-collapse: collapse; }
td { padding: 0.6mm 0; border-bottom: 1px dashed #000; }
td.n { text-align: end; white-space: nowrap; font-variant-numeric: tabular-nums; }
</style></head><body><h1>Z</h1><table><tr><td>الإجمالي</td><td class="n">1,000.00</td></tr></table></body></html>`);
    expect(zA4Html("Z", "s", rows, "ar")).not.toContain(".logo");
    expect(zA4Html("Z", "s", rows, "ar")).toContain("</style></head><body><h1>Z</h1><p>s</p>");
  });
});

function receipt80Logo() {
  return receipt80({ ...({} as ReceiptData), invoice: { lines: [], totals: { subtotal: "0", discount_total: "0", tax_total: "0", total: "0" }, payments: [], change_due: "0", number: "1" } as unknown as ReceiptData["invoice"],
    company: "", branch: { name: "", address: null, phone: null }, cashier: "", customer: null, names: {}, shareUrl: null, printedAt: "", labels: LABELS, lang: "ar" });
}
