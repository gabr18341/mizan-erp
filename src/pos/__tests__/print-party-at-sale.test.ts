import "fake-indexeddb/auto";
import { describe, expect, it } from "vitest";
import { createPosClient } from "../client-service";
import { pendingOutbox } from "../local-repository";
import type { PosDb } from "../local-repository";
import { buildSyncBatch, docBytes, syncDocBytes } from "../protocol";
import type { OutboxDoc } from "../protocol";
import { customerIdentityRows, identityLines, receiptBuyer } from "../print/receipt-core";
import { receipt80 } from "../print/receipt80";
import type { PosBootstrap, PosInvoice } from "../types";
import { bootstrap, freshDb, IDS, ITEMS } from "./fixtures";

// Mizan missing fields M7, fix round 1: the POS receipt names its buyer as he was at the SALE. The till keeps the customer's name, tax number
// and commercial registration on its local invoice when it sells (printedCustomer) and prints from it, a reprint of the last invoice too; a
// local invoice of an older build (no printedCustomer) still prints from the device's customer cache. printedCustomer stays on the device:
// the pos_sync payload is exactly what it was (pos_doc_sync refuses an unknown key; the server keeps its own snapshot at the upload).

const NOW = () => new Date("2026-12-06T09:00:00Z");
const CASH = [{ method: "cash" as const, amount: "10000", currency: "SDG" as const }];

/** a till whose credit customer has a tax number and a registration (and a national ID the server would never send: ignored) */
async function till() {
  const base = bootstrap().customers;
  const over: Partial<PosBootstrap> = {
    customers: [base[0], { ...base[1], customer_type: "company", tax_number: "300-111", commercial_registration: "CR-77" }],
  };
  const db = await freshDb(over);
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW });
  await pos.openShift("0");
  return { db, pos };
}

async function sell(pos: Awaited<ReturnType<typeof till>>["pos"], customerId: string | null): Promise<PosInvoice> {
  await pos.addByBarcode(ITEMS.a.units[0].barcodes[0]);
  if (customerId) await pos.setCustomer(customerId);
  return pos.checkout(CASH);
}

const outboxInvoices = async (db: PosDb) => (await pendingOutbox(db, 50)).filter((r) => r.kind === "invoice");

describe("the till keeps the buyer on its local invoice at the sale", () => {
  it("a customer's sale: his name, tax number and registration as cached at that moment", async () => {
    const { db, pos } = await till();
    const inv = await sell(pos, IDS.credit);
    const want = { name: "عميل آجل", taxNumber: "300-111", commercialRegistration: "CR-77" };
    expect(inv.printedCustomer).toEqual(want);
    expect(((await outboxInvoices(db))[0].doc as PosInvoice).printedCustomer).toEqual(want);
  });

  it("the cash customer, or no customer: null (no buyer printed)", async () => {
    const { pos } = await till();
    expect((await sell(pos, null)).printedCustomer).toBeNull();
    expect((await sell(pos, IDS.cashCustomer)).printedCustomer).toBeNull();
  });

  it("a later change of the cached customer does not change what the invoice prints (a reprint of the last invoice too)", async () => {
    const { db, pos } = await till();
    const inv = await sell(pos, IDS.credit);
    await db.customers.update(IDS.credit, { name: "اسم جديد", tax_number: "999", commercial_registration: null });
    const now = await db.customers.get(IDS.credit);
    expect(receiptBuyer(inv, now)).toEqual({ customer: "عميل آجل", customerIdentity: { taxNumber: "300-111", commercialRegistration: "CR-77" } });
    const stored = (await outboxInvoices(db))[0].doc as PosInvoice;
    expect(receiptBuyer(stored, now).customer).toBe("عميل آجل");
  });
});

describe("receiptBuyer: what a receipt prints of its buyer", () => {
  const cached = { name: "عميل الكاش المحلي", is_cash_customer: false, tax_number: "555", commercial_registration: null };

  it("an invoice of an older build (no printedCustomer): the device's cache, as before", () => {
    // T007 Task 3 (A5, a scope decision, not a weakening): an older invoice kept no buyer, so it prints the cached NAME only, never a tax
    // number the customer was given after the sale (was: the cached tax number "555")
    expect(receiptBuyer({}, cached)).toEqual({ customer: "عميل الكاش المحلي", customerIdentity: null });
    expect(receiptBuyer({}, { ...cached, is_cash_customer: true })).toEqual({ customer: null, customerIdentity: null });
    expect(receiptBuyer({}, undefined)).toEqual({ customer: null, customerIdentity: null });
  });

  it("printedCustomer null with no customer_id: no buyer, whatever the cache holds", () => {
    expect(receiptBuyer({ printedCustomer: null }, cached)).toEqual({ customer: null, customerIdentity: null });
  });

  it("a kept buyer with nothing set prints his name only; kept values are cleaned as a cached one (not trusted)", () => {
    expect(receiptBuyer({ printedCustomer: { name: "أحمد", taxNumber: null, commercialRegistration: null } }, cached))
      .toEqual({ customer: "أحمد", customerIdentity: null });
    expect(receiptBuyer({ printedCustomer: { name: "أحمد", taxNumber: "\u202E300\n111", commercialRegistration: "x".repeat(90) } }, undefined))
      .toEqual({ customer: "أحمد", customerIdentity: { taxNumber: "300 111", commercialRegistration: "x".repeat(60) } });
  });

  it("a malformed kept buyer never throws and prints no buyer", () => {
    for (const v of [{ name: 5 }, { name: " " }, "x", [], 7]) {
      expect(receiptBuyer({ printedCustomer: v as never }, cached)).toEqual({ customer: null, customerIdentity: null });
    }
  });
});

describe("the upload payload is unchanged (printedCustomer never leaves the device)", () => {
  const PAYLOAD_KEYS = ["cashier_member_id", "change_due", "client_created_at", "client_uuid", "currency", "customer_id", "discount", "lines",
    "number", "payments", "share_token", "shift_client_uuid", "totals", "type"];

  it("an invoice sold to a customer uploads exactly the keys pos_sync takes, the stored invoice keeps its buyer", async () => {
    const { db, pos } = await till();
    await sell(pos, IDS.credit);
    const rows = (await pendingOutbox(db, 50)) as OutboxDoc[];
    const batch = buildSyncBatch(rows);
    const sent = batch.docs.find((d) => d.kind === "invoice")!.payload as unknown as Record<string, unknown>;
    expect(Object.keys(sent).sort()).toEqual(PAYLOAD_KEYS);
    // T007 Task 3: printedSeller is the second local-only key (LOCAL_ONLY_KEYS), so the payload is the document without both
    const { printedCustomer, printedSeller, ...rest } = (await outboxInvoices(db))[0].doc as PosInvoice;
    expect(printedCustomer).not.toBeUndefined();
    expect(printedSeller).not.toBeUndefined();
    expect(sent).toEqual(rest);
    expect(JSON.stringify(batch)).not.toContain("300-111");
    // the stored document itself is untouched by the upload's builder
    expect(((await outboxInvoices(db))[0].doc as PosInvoice).printedCustomer?.taxNumber).toBe("300-111");
  });

  it("the request's size is measured on what is sent (docBytes = the payload without printedCustomer)", async () => {
    const { db, pos } = await till();
    await sell(pos, IDS.credit);
    const row = (await outboxInvoices(db))[0] as OutboxDoc;
    const payload: Partial<PosInvoice> = { ...(row.doc as PosInvoice) };
    delete payload.printedCustomer;
    delete payload.printedSeller; // T007 Task 3: the second local-only key
    expect(docBytes(row)).toBe(syncDocBytes({ kind: row.kind, seq: row.seq, payload }));
    expect(docBytes(row)).toBeLessThan(syncDocBytes({ kind: row.kind, seq: row.seq, payload: row.doc }));
  });

  it("other documents (shift, cash movement, close) are sent as they are", async () => {
    const { db } = await till();
    const rows = (await pendingOutbox(db, 50)) as OutboxDoc[];
    const shift = rows.find((r) => r.kind === "shift")!;
    expect(buildSyncBatch([shift]).docs[0].payload).toEqual(shift.doc);
  });
});

describe("T007 Task 3 (A5): what is printed is what was kept at the sale, and the name always stays", () => {
  const cached = { name: "عميل آجل", is_cash_customer: false, tax_number: "300-LATER", commercial_registration: "CR-LATER" };

  it("an older invoice (no printedCustomer) with a customer in the cache: his name, no tax number", () => {
    expect(receiptBuyer({ customer_id: IDS.credit }, cached)).toEqual({ customer: "عميل آجل", customerIdentity: null });
  });

  it("printedCustomer null with the customer_id of a non-cash customer in the cache: the name only", () => {
    expect(receiptBuyer({ printedCustomer: null, customer_id: IDS.credit }, cached)).toEqual({ customer: "عميل آجل", customerIdentity: null });
    // no customer_id: nothing (the cash sale), whatever the cache holds
    expect(receiptBuyer({ printedCustomer: null, customer_id: null }, cached)).toEqual({ customer: null, customerIdentity: null });
    // the customer is not in the cache any more: nothing to print, never a throw
    expect(receiptBuyer({ printedCustomer: null, customer_id: IDS.credit }, undefined)).toEqual({ customer: null, customerIdentity: null });
  });

  it("the cash customer: nothing, kept or cached", () => {
    const cash = { ...cached, is_cash_customer: true };
    expect(receiptBuyer({ customer_id: IDS.cashCustomer }, cash)).toEqual({ customer: null, customerIdentity: null });
    expect(receiptBuyer({ printedCustomer: null, customer_id: IDS.cashCustomer }, cash)).toEqual({ customer: null, customerIdentity: null });
  });

  it("the labels: the buyer's rows say «الرقم الضريبي للعميل», the seller's line says «الرقم الضريبي»", async () => {
    const { db, pos } = await till();
    const inv = await sell(pos, IDS.credit);
    void db;
    const labels = {
      invoice: "فاتورة", date: "التاريخ", cashier: "الكاشير", customer: "العميل", qty: "الكمية", price: "السعر", total: "الإجمالي",
      subtotal: "المجموع", discount: "الخصم", tax: "الضريبة", change: "الباقي", scan: "امسح", thanks: "شكراً", currency: "ج.س",
      methods: { cash: "نقداً", bank: "بنكك", credit: "آجل", cash_usd: "نقداً بالدولار" },
      taxNumber: "الرقم الضريبي", commercialRegistration: "السجل التجاري",
      customerTaxNumber: "الرقم الضريبي للعميل", customerCommercialRegistration: "السجل التجاري للعميل",
    };
    const buyer = receiptBuyer(inv, undefined);
    const d = {
      invoice: inv, company: "شركة", branch: { name: "ف", address: null, phone: null }, cashier: "ك", customer: buyer.customer,
      customerIdentity: buyer.customerIdentity, names: {}, shareUrl: null, printedAt: "x", labels, lang: "ar" as const,
      identity: { legalName: null, nameEn: null, taxNumber: "300-SELLER", commercialRegistration: "CR-SELLER", address: null, phone: null },
    };
    expect(customerIdentityRows(d)).toEqual([
      { label: "الرقم الضريبي للعميل", value: "300-111" },
      { label: "السجل التجاري للعميل", value: "CR-77" },
    ]);
    expect(identityLines(d)).toBe("<p>الرقم الضريبي: <bdi>300-SELLER</bdi></p><p>السجل التجاري: <bdi>CR-SELLER</bdi></p>");
    const html = receipt80(d);
    expect(html).toContain("<td>الرقم الضريبي للعميل</td><td class=\"n\"><bdi>300-111</bdi></td>");
    // labels without the buyer's keys (an older caller): the company's labels, as before
    const { customerTaxNumber: _a, customerCommercialRegistration: _b, ...older } = labels;
    void _a; void _b;
    expect(customerIdentityRows({ ...d, labels: older })[0].label).toBe("الرقم الضريبي");
  });
});

describe("T007 Task 3 fix round 1: the printed buyer's name is cleaned (a cached or kept value is not trusted)", () => {
  it("the cache fallback and the kept buyer print the cleaned name", () => {
    const dirty = "  عميل\u202E\nآجل\u0007 ";
    expect(receiptBuyer({ customer_id: IDS.credit }, { name: dirty, is_cash_customer: false }).customer).toBe("عميل آجل");
    expect(receiptBuyer({ printedCustomer: null, customer_id: IDS.credit }, { name: dirty, is_cash_customer: false }).customer).toBe("عميل آجل");
    expect(receiptBuyer({ printedCustomer: { name: dirty, taxNumber: null, commercialRegistration: null } }, undefined).customer).toBe("عميل آجل");
    expect(receiptBuyer({ printedCustomer: { name: "x".repeat(250), taxNumber: null, commercialRegistration: null } }, undefined).customer).toBe("x".repeat(200));
    // a blank cached name: nothing to print
    expect(receiptBuyer({ customer_id: IDS.credit }, { name: " \u202E ", is_cash_customer: false })).toEqual({ customer: null, customerIdentity: null });
  });
});
