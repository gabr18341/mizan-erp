import { NextIntlClientProvider } from "next-intl";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import type { LookupItem } from "@/types/inventory";
import { SaleLinesEditor } from "../components/SaleLinesEditor";
import type { SaleLinesEditorProps } from "../components/SaleLinesEditor";
import { lineErrorsByKey, lineProblemKey, pickedLine, repriceLines } from "../components/sale-lines-model";
import type { SaleLine } from "../components/sale-lines-model";
// the old import path keeps working (the line exports are re-exported, not moved)
import { addLine as addLineOld } from "../components/sale-model";
import { addLine } from "../components/sale-lines-model";

const line = (key: string, itemId: string, price: string | null, extra: Partial<SaleLine> = {}): SaleLine => ({
  key, itemId, itemUnitId: `${itemId}-u`, name: `صنف ${itemId}`, unitName: "حبة", qty: "1", price, code: `C-${itemId}`, taxId: null, priceIssue: null, ...extra,
});

const item = (id: string, amount: string | null): LookupItem => ({
  id, code: `C-${id}`, nameAr: `صنف ${id}`, nameEn: null, kind: "stock" as LookupItem["kind"], priceCurrency: "SDG", taxId: null, isWeighed: false,
  scaleCode: null, match: "code", matchedItemUnitId: null,
  units: [{ itemUnitId: `${id}-u`, unitId: "u", nameAr: "حبة", factor: "1", barcodes: [], price: amount === null ? null : { amount, native: amount, currency: "SDG", source: "list" } }],
});

function render(p: Partial<SaleLinesEditorProps> = {}) {
  const props: SaleLinesEditorProps = {
    companyId: "c1", lines: [line("a", "i1", "100.00")], onChange: () => {}, currency: "SDG", priceListId: null, usdRate: null, taxes: {},
    canOverridePrice: false, warehouseId: "w1", errors: {}, branchId: "b1", ...p,
  };
  return renderToStaticMarkup(
    <NextIntlClientProvider locale="ar" messages={ar} timeZone="Africa/Khartoum">
      <SaleLinesEditor {...props} />
    </NextIntlClientProvider>,
  );
}

const headers = (html: string) => [...html.matchAll(/<th[^>]*>(.*?)<\/th>/g)].map((m) => m[1].replace(/<[^>]+>/g, "").trim()).filter(Boolean);

describe("SaleLinesEditor", () => {
  it("a quote (warehouseId null) has no batch column and no stock hint: the columns are item, qty, price, tax, line total", () => {
    const html = render({ warehouseId: null });
    const s = ar.sales.sale;
    const cols = headers(html);
    for (const k of [s.item, s.qty, s.price, s.tax, s.lineTotal]) expect(cols).toContain(k);
    expect(cols.some((h) => /دفعة|الدفعة|batch/i.test(h))).toBe(false);
    expect(html).not.toMatch(/الرصيد|المتاح|in stock/i);
    // the sale's columns are the same: the warehouse adds nothing today (no behaviour change)
    expect(headers(render({ warehouseId: "w1" }))).toEqual(cols);
  });

  it("the price is read only for a sale and an input when the price may be typed (a quote)", () => {
    expect(render({ canOverridePrice: false })).not.toMatch(/<input[^>]*value="100.00"/);
    expect(render({ canOverridePrice: true })).toMatch(/<input[^>]*value="100.00"/);
  });

  it("a typed price (a quote) is checked on its line: negative, too many decimals or emptied is said, a good one is not (Task 9)", () => {
    const bad = ar.sales.sale.lineProblem.price;
    for (const price of ["-5", "12.34567", ""]) {
      const html = render({ canOverridePrice: true, lines: [line("a", "i1", price)] });
      expect(html).toContain(bad);
      expect(html).toMatch(/<input[^>]*aria-invalid="true"/);
    }
    expect(render({ canOverridePrice: true, lines: [line("a", "i1", "12.3456")] })).not.toContain(bad);
    // the sale's read-only price is never judged as typed
    expect(render({ canOverridePrice: false, lines: [line("a", "i1", "-5")] })).not.toContain(bad);
  });

  it("a server error given by line key is said on that line; the footer shows the total it is given", () => {
    const lines = [line("a", "i1", "100.00"), line("b", "i2", "50.00")];
    const html = render({ lines, errors: lineErrorsByKey(lines, { 2: "السعر تغير" }), total: "175.00" });
    expect(html).toContain("السعر تغير");
    expect(html).toContain('data-testid="sale-total"');
    expect(html).toMatch(/data-testid="sale-total"[^>]*>[^<]*175/);
  });
});

describe("sale-lines-model", () => {
  it("reprice keeps a line picked during an in-flight reprice (the found.has guard, R1-m-2)", () => {
    const before = [line("a", "i1", "100.00")];
    const found = new Map([["i1", item("i1", "120.00")]]);
    const { changed, apply } = repriceLines(before, found, { currency: "SDG", rate: null });
    expect(changed).toBe(1);
    // while the prices were read, the user picked i2, priced already from the new list
    const now = [...before, line("b", "i2", "70.00")];
    const after = apply(now);
    expect(after.map((l) => l.price)).toEqual(["120.00", "70.00"]);
    expect(after[1]).toBe(now[1]);
  });

  it("reprice marks a line the new list has no price for", () => {
    const { changed, apply } = repriceLines([line("a", "i1", "100.00")], new Map([["i1", item("i1", null)]]), { currency: "SDG", rate: null });
    expect(changed).toBe(1);
    expect(apply([line("a", "i1", "100.00")])[0]).toMatchObject({ price: null, priceIssue: "noPrice" });
  });

  it("a picked item comes in its base unit with the list price; an item without units is not added", () => {
    expect(pickedLine(item("i1", "15.50"), { currency: "SDG", rate: null })).toMatchObject({ itemId: "i1", itemUnitId: "i1-u", price: "15.50", priceIssue: null, code: "C-i1" });
    expect(pickedLine({ ...item("i1", "1"), units: [] }, { currency: "SDG", rate: null })).toBeNull();
  });

  it("a line problem's message key; a pound price on a dollar invoice says it needs the rate", () => {
    expect(lineProblemKey(undefined, "SDG")).toBeUndefined();
    expect(lineProblemKey("noRate", "SDG")).toBe("lineProblem.noRate");
    expect(lineProblemKey("noRate", "USD")).toBe("lineProblem.noRateUsdInvoice");
  });

  it("the line exports are the same functions from both paths", () => {
    expect(addLine).toBe(addLineOld);
  });
});
