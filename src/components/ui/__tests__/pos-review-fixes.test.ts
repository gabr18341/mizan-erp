import { createElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import { NotFound } from "../NotFound";

vi.mock("next/navigation", () => ({ usePathname: () => "/c1/missing", useParams: () => ({ companyId: "c1" }) }));

const messages = { eyebrow: "خطأ", title: "الصفحة غير موجودة", body: "لم نجد هذه الصفحة.", pathLabel: "العنوان", home: "الرئيسية", back: "رجوع" };

describe("NotFound landmark (review B1)", () => {
  it("standing alone it is the page's <main>", () => {
    const out = html(createElement(NotFound, { messages }));
    expect(out).toMatch(/^<main class="mz-notfound"/);
  });
  it("inset (inside AppShell's <main id=\"main\">) it renders no second <main>", () => {
    const out = html(createElement(NotFound, { messages, inset: true }));
    expect(out).not.toContain("<main");
    expect(out).toMatch(/^<div class="mz-notfound mz-notfound--inset"/);
  });
});

describe("BrandLogo place (the app shell's logos, now drawn on the server: review C1)", () => {
  it("place top / side give the same classes AppShell gave before", async () => {
    const { BrandLogo } = await import("../../brand/BrandLogo");
    expect(html(createElement(BrandLogo, { label: "ميزان", place: "top" }))).toContain('class="mz-logo mz-logo--mark mz-logo--top"');
    expect(html(createElement(BrandLogo, { label: "ميزان", place: "side" }))).toContain('class="mz-logo mz-logo--mark mz-logo--side"');
  });
});

describe("PosCartLines: a line waiting for its weight (review M2)", () => {
  it("shows the quantity field empty and marked, with the hint linked to it; a refusal takes the hint's place", async () => {
    const { PosCartLines } = await import("../PosCart");
    const noop = () => {};
    const line = { id: "l1", name: "فول مدمس", detail: "2,000.00 × 1", total: "2,000.00", qty: "1", decimal: true,
      labels: { qty: "كمية فول مدمس", minus: "أنقص", plus: "زد", remove: "احذف" }, needsWeight: { hint: "الوزن مطلوب" } };
    const props = { label: "أصناف", selectedId: null, flashId: null, empty: "", onSelect: noop, onStep: noop, onQty: noop, onPrice: noop, onRemove: noop };
    const out = html(createElement(PosCartLines, { ...props, lines: [line] }));
    expect(out).toMatch(/id="pos-qty-l1"[^>]*aria-invalid="true"[^>]*aria-describedby="pos-line-err-l1"[^>]*value=""/);
    expect(out).toContain('<p id="pos-line-err-l1" class="mz-pos-line__error">الوزن مطلوب</p>');
    const refused = html(createElement(PosCartLines, { ...props, lines: [{ ...line, error: "الكمية غير صحيحة" }] }));
    expect(refused).toContain(">الكمية غير صحيحة</p>");
    expect(refused).not.toContain("الوزن مطلوب");
    const weighed = html(createElement(PosCartLines, { ...props, lines: [{ ...line, needsWeight: null }] }));
    expect(weighed).toContain('value="1"');
    expect(weighed).not.toContain("aria-invalid");
  });
});
