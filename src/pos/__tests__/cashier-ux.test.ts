import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import { createPosClient, heldSummary } from "../client-service";
import { waPhone, whatsappHref } from "../share";
import { freshDb, IDS, ITEMS } from "./fixtures";

const NOW = () => new Date("2026-12-06T09:00:00Z");
const barcode = (i: { units: { barcodes: string[] }[] }) => i.units[0].barcodes[0];

async function client() {
  const db = await freshDb();
  const pos = createPosClient({ db, cashierMemberId: IDS.cashier, now: NOW, print: vi.fn() });
  return { db, pos };
}

describe("held carts (M3): what each row says", () => {
  it("lines, the total as the till charges it (with its discounts) and the customer", async () => {
    const { db, pos } = await client();
    await pos.openShift("0");
    const a = await pos.addByBarcode(barcode(ITEMS.a));
    pos.setQty(a!.id, "3");
    await pos.addByBarcode(barcode(ITEMS.b));
    await pos.setCustomer(IDS.credit);
    await pos.applyDiscount(null, "10"); // within the branch limit
    const before = pos.totals().total;
    await pos.hold();
    const [h] = await db.held.toArray();
    expect(heldSummary(h.cart)).toEqual({ lines: 2, total: before, customerId: IDS.credit, unpriced: 0 });
    expect(before).toBe("16200.00"); // 18,000 less 10 %
  });

  it("an unreadable cart: no lines, no total", () => {
    expect(heldSummary(null)).toEqual({ lines: 0, total: "0.00", customerId: null, unpriced: 0 });
  });
});

describe("open shift prefill (M6, owner decision 6): the last close counted on this device", () => {
  it("none before any close; then the newest close's count", async () => {
    const { pos } = await client();
    expect(await pos.lastCloseCount()).toBeNull();
    await pos.openShift("0");
    await pos.closeShift("12500");
    expect(await pos.lastCloseCount()).toBe("12500.00");
  });
});

describe("WhatsApp link (H5)", () => {
  it("a Sudanese local number gets 249; + and 00 are dropped; Arabic digits are read", () => {
    expect(waPhone("0912345678")).toBe("249912345678");
    expect(waPhone("+249 91 234 5678")).toBe("249912345678");
    expect(waPhone("00249912345678")).toBe("249912345678");
    expect(waPhone("٠٩١٢٣٤٥٦٧٨")).toBe("249912345678");
    expect(waPhone("")).toBeNull();
    expect(waPhone("123")).toBeNull();
  });

  it("the chat with the customer, else WhatsApp's contact picker; the text is encoded", () => {
    expect(whatsappHref("0912345678", "فاتورة 1\nhttps://x/share/a")).toBe(`https://wa.me/249912345678?text=${encodeURIComponent("فاتورة 1\nhttps://x/share/a")}`);
    expect(whatsappHref(null, "hi")).toBe("https://wa.me/?text=hi");
  });
});
