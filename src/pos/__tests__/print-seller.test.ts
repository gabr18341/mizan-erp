import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { createPosClient } from "../client-service";
import { getMeta, pendingOutbox, saveDelta, setMeta } from "../local-repository";
import type { PosDb } from "../local-repository";
import { a4 } from "../print/a4";
import { identityLines, receiptSeller } from "../print/receipt-core";
import type { ReceiptData } from "../print/receipt-core";
import { receipt58 } from "../print/receipt58";
import { receipt80 } from "../print/receipt80";
import { buildSyncBatch } from "../protocol";
import type { OutboxDoc } from "../protocol";
import type { PosCommon, PosDelta, PosInvoice } from "../types";
import { bootstrap, freshDb, IDS, ITEMS } from "./fixtures";

// T007 Task 3 (T7-A1, Review Focus 4): the POS till prints the SELLER as it was at the sale. The device keeps the company's name and legal
// identity on its local invoice when it sells (printedSeller, local only, like printedCustomer) and every print of that invoice (58 / 80 mm,
// A4, a reprint before or after the upload) reads it, never the company the cache holds now. A local invoice of an older build (no
// printedSeller) prints the cached company NAME only, with no identity lines: the mirror of the server's name-only backfill.

const NOW = () => new Date("2026-12-06T09:00:00Z");
const CASH = [{ method: "cash" as const, amount: "10000", currency: "SDG" as const }];

const LABELS = {
  invoice: "فاتورة", date: "التاريخ", cashier: "الكاشير", customer: "العميل", qty: "الكمية", price: "السعر", total: "الإجمالي",
  subtotal: "المجموع", discount: "الخصم", tax: "الضريبة", change: "الباقي", scan: "امسح لعرض الفاتورة", thanks: "شكراً لزيارتكم",
  currency: "ج.س", methods: { cash: "نقداً", bank: "بنكك", credit: "آجل", cash_usd: "نقداً بالدولار" },
  taxNumber: "الرقم الضريبي", commercialRegistration: "السجل التجاري",
  customerTaxNumber: "الرقم الضريبي للعميل", customerCommercialRegistration: "السجل التجاري للعميل",
};

/** the company profile at the sale ("old") and after the owner changed it from another device ("new") */
const OLD = {
  legal_name: "شركة الأمل القديمة", name_en: "Old Amal Co.", tax_number: "300-OLD-1", commercial_registration: "CR-OLD",
  address: "شارع قديم", city: "الخرطوم", country: "السودان", phone: "0912000001", email: "old@amal.example",
};
const NEW = {
  name: "الأمل الجديدة", legal_name: "شركة الأمل الجديدة", name_en: "New Amal Co.", tax_number: "300-NEW-9", commercial_registration: "CR-NEW",
  address: "شارع جديد", city: "بحري", country: "السودان", phone: "0912000009", email: "new@amal.example",
};

async function tillWith(company: Partial<PosCommon["company"]>) {
  const base = bootstrap();
  const db = await freshDb({ company: { ...base.company, ...company } });
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
  await pos.openShift("0");
  return { db, pos };
}

async function sell(pos: Awaited<ReturnType<typeof tillWith>>["pos"]): Promise<PosInvoice> {
  await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
  return pos.checkout(CASH);
}

/** the receipt data as PosTill.receiptOf builds it: the seller from receiptSeller (the invoice first, the cache only for an older one) */
async function receiptData(db: PosDb, invoice: PosInvoice): Promise<ReceiptData> {
  const cached = await getMeta<PosCommon["company"]>(db, "company");
  const seller = receiptSeller(invoice, cached, "ar");
  return {
    invoice, company: seller.company, identity: seller.identity, branch: { name: "الرئيسي", address: null, phone: null }, cashier: "كاشير",
    customer: null, names: { [ITEMS.a.units[0].id]: "سكر" }, shareUrl: null, printedAt: "06/12/2026 11:00", labels: LABELS, lang: "ar",
  };
}

async function changeProfile(db: PosDb, over: Partial<PosCommon["company"]>) {
  const b = bootstrap();
  const company = { ...b.company, ...over };
  const delta: PosDelta = { ...b, company, items: [], deleted_items: [], customers: [], issues: [] };
  await saveDelta(db, delta);
  expect((await getMeta<PosCommon["company"]>(db, "company"))?.tax_number).toBe(over.tax_number ?? undefined);
}

const storedInvoice = async (db: PosDb) => (await pendingOutbox(db, 50)).find((r) => r.kind === "invoice")!.doc as PosInvoice;

describe("the till keeps the seller on its local invoice at the sale", () => {
  it("printedSeller holds the cached company's name and the nine identity fields then (no email), each absent one null", async () => {
    const { db, pos } = await tillWith(OLD);
    const inv = await sell(pos);
    const want = {
      name: "شركة", legal_name: OLD.legal_name, name_en: OLD.name_en, tax_number: OLD.tax_number, commercial_registration: OLD.commercial_registration,
      address: OLD.address, city: OLD.city, country: OLD.country, phone: OLD.phone,
    };
    expect(inv.printedSeller).toEqual(want);
    expect((await storedInvoice(db)).printedSeller).toEqual(want);
    // a company whose profile is empty: its name and nulls (the paper prints the name only, as before)
    const blank = await tillWith({});
    expect((await sell(blank.pos)).printedSeller).toEqual({
      name: "شركة", legal_name: null, name_en: null, tax_number: null, commercial_registration: null, address: null, city: null, country: null, phone: null,
    });
  });

  it("offline, the profile changes on another device, the reprint before and after the upload prints the seller of the sale (58, 80, A4)", async () => {
    const { db, pos } = await tillWith(OLD);
    await sell(pos);
    await changeProfile(db, NEW);
    // before the upload: the stored invoice
    const before = await receiptData(db, await storedInvoice(db));
    // after the upload: the row is marked synced, its document is the same
    const row = (await pendingOutbox(db, 50)).find((r) => r.kind === "invoice")!;
    await db.outbox.update(row.key, { status: "synced", serverId: "srv-1", syncedAt: "2026-12-06T09:05:00Z" });
    const after = await receiptData(db, (await db.outbox.get(row.key))!.doc as PosInvoice);
    for (const d of [before, after]) {
      for (const html of [receipt58(d), receipt80(d), a4(d)]) {
        expect(html).toContain(`<h1>${OLD.legal_name}</h1>`);
        expect(html).toContain("<bdi>300-OLD-1</bdi>");
        expect(html).toContain("CR-OLD");
        expect(html).toContain("شارع قديم");
        for (const v of [NEW.legal_name, NEW.tax_number, NEW.commercial_registration, NEW.address, NEW.name, NEW.phone]) expect(html).not.toContain(v);
      }
      expect(a4(d)).toContain("Old Amal Co.");
      expect(a4(d)).not.toContain("New Amal Co.");
    }
  });

  it("a sale made BEFORE the profile was filled keeps printing the name only once it is filled", async () => {
    const { db, pos } = await tillWith({});
    const inv = await sell(pos);
    await changeProfile(db, NEW);
    const d = await receiptData(db, inv);
    expect(d.company).toBe("شركة");
    expect(identityLines(d)).toBe("");
    for (const html of [receipt58(d), receipt80(d), a4(d)]) {
      expect(html).toContain("<h1>شركة</h1>");
      for (const v of [NEW.legal_name, NEW.tax_number, NEW.name]) expect(html).not.toContain(v);
    }
  });

  it("a sale made after the profile was filled carries it, and a later change does not change it", async () => {
    const { db, pos } = await tillWith({});
    await changeProfile(db, NEW);
    const inv = await sell(pos);
    expect(inv.printedSeller?.tax_number).toBe(NEW.tax_number);
    await changeProfile(db, { ...NEW, tax_number: "300-LATER", legal_name: "اسم لاحق" });
    const html = receipt80(await receiptData(db, inv));
    expect(html).toContain("<bdi>300-NEW-9</bdi>");
    expect(html).not.toContain("300-LATER");
    expect(html).not.toContain("اسم لاحق");
  });

  it("printedSeller never leaves the device: the upload request has neither it nor printedCustomer, nor any of its values", async () => {
    const { db, pos } = await tillWith(OLD);
    await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
    await pos.setCustomer(IDS.credit);
    await pos.checkout(CASH);
    const stored = await storedInvoice(db);
    expect(stored.printedSeller).toBeTruthy();
    expect(stored.printedCustomer).toBeTruthy();
    const batch = buildSyncBatch((await pendingOutbox(db, 50)) as OutboxDoc[]);
    const sent = batch.docs.find((x) => x.kind === "invoice")!.payload as unknown as Record<string, unknown>;
    expect("printedSeller" in sent).toBe(false);
    expect("printedCustomer" in sent).toBe(false);
    const json = JSON.stringify(batch);
    for (const v of ["printedSeller", "printedCustomer", OLD.legal_name, OLD.tax_number, OLD.commercial_registration, OLD.address]) expect(json).not.toContain(v);
    // the stored document is untouched by the builder
    expect((await storedInvoice(db)).printedSeller?.tax_number).toBe(OLD.tax_number);
  });
});

describe("receiptSeller: what a receipt prints of its seller", () => {
  const cached = { id: IDS.company, ...NEW, name: "الاسم في الذاكرة" };

  it("an invoice that kept its seller: that seller, whatever the cache holds", () => {
    const inv = { printedSeller: { name: "شركة", legal_name: OLD.legal_name, name_en: null, tax_number: OLD.tax_number, commercial_registration: null,
      address: OLD.address, city: null, country: null, phone: null } };
    expect(receiptSeller(inv, cached, "ar")).toEqual({
      company: "شركة",
      identity: { legalName: OLD.legal_name, nameEn: null, taxNumber: OLD.tax_number, commercialRegistration: null, address: OLD.address, phone: null },
    });
  });

  it("an OLD stored local invoice (written before this build: no printedSeller, no printedCustomer): the cached name only, no identity", () => {
    // the shape of an invoice a device in production stored before T007 (keys as PosInvoice had them then)
    const old = {
      client_uuid: "0193a000-0000-7000-8000-000000000001", number: "T1-000041", shift_client_uuid: "0193a000-0000-7000-8000-000000000000",
      cashier_member_id: IDS.cashier, client_created_at: "2026-12-01T10:00:00.000Z", customer_id: null, currency: "SDG", lines: [], discount: "0",
      totals: { subtotal: "0", discount_total: "0", tax_total: "0", total: "0" }, payments: [], change_due: "0.00", type: "invoice", share_token: "tok",
    } as unknown as PosInvoice;
    const s = receiptSeller(old, cached, "ar");
    expect(s).toEqual({ company: "الاسم في الذاكرة", identity: null });
    const d: ReceiptData = { invoice: old, company: s.company, identity: s.identity, branch: { name: "الرئيسي", address: null, phone: null }, cashier: "ك",
      customer: null, names: {}, shareUrl: null, printedAt: "x", labels: LABELS, lang: "ar" };
    expect(identityLines(d)).toBe("");
    for (const html of [receipt58(d), receipt80(d), a4(d)]) {
      expect(html).toContain("<h1>الاسم في الذاكرة</h1>");
      for (const v of [NEW.legal_name, NEW.tax_number, NEW.commercial_registration, NEW.address, NEW.phone, "New Amal Co."]) expect(html).not.toContain(v);
    }
    // no cache at all: an empty name, never a throw
    expect(receiptSeller(old, undefined, "ar")).toEqual({ company: "", identity: null });
    expect(receiptSeller(old, { name: 5 }, "ar")).toEqual({ company: "", identity: null });
  });

  it("a malformed kept seller never throws and prints a name (its own when it is a text, else the cached one); values are cleaned", () => {
    for (const v of [5, "x", [], null, { name: 7 }, { name: "  " }, { tax_number: "300" }]) {
      const s = receiptSeller({ printedSeller: v as never }, cached, "ar");
      expect(s.company).toBe("الاسم في الذاكرة");
    }
    const s = receiptSeller({ printedSeller: { name: "شركة", tax_number: "\u202E300\n111", legal_name: 9 } as never }, cached, "ar");
    expect(s.company).toBe("شركة");
    expect(s.identity?.taxNumber).toBe("300 111");
    expect(s.identity?.legalName).toBeNull();
    // the kept object's address joins with the language's comma
    expect(receiptSeller({ printedSeller: { name: "x", address: "Nimir St", city: "Khartoum" } as never }, cached, "en").identity?.address).toBe("Nimir St, Khartoum");
    // the receipt prints from such a value without throwing
    const d: ReceiptData = { invoice: { lines: [], payments: [], totals: { subtotal: "0", discount_total: "0", tax_total: "0", total: "0" }, change_due: "0", number: "n" } as never,
      company: s.company, identity: s.identity, branch: { name: "ف", address: null, phone: null }, cashier: "ك", customer: null, names: {}, shareUrl: null,
      printedAt: "x", labels: LABELS, lang: "ar" };
    expect(() => receipt80(d)).not.toThrow();
    expect(receipt80(d)).toContain("<h1>شركة</h1>");
  });
});

describe("the seller kept at a sale is the cache at that moment (setMeta, no network)", () => {
  it("reads getMeta(company) at the sale: a cache changed just before the sale is what it keeps", async () => {
    const { db, pos } = await tillWith(OLD);
    const c = (await getMeta<PosCommon["company"]>(db, "company"))!;
    await setMeta(db, "company", { ...c, tax_number: "300-JUST-NOW" });
    expect((await sell(pos)).printedSeller?.tax_number).toBe("300-JUST-NOW");
  });
});
