import { createElement } from "react";
import type { ReactElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { BalanceLoader } from "../BalanceLoader";
import { Button } from "../Button";
import { FactGrid } from "../FactGrid";
import { KpiCard } from "../KpiCard";
import { NavCard, NavCardGrid } from "../NavCard";
import { PageSkeleton, Skeleton, SkeletonTable } from "../Skeleton";

const h = createElement as unknown as (type: unknown, props?: unknown, ...children: unknown[]) => ReactElement;

describe("waiting feedback", () => {
  it("a pending button is disabled, busy, shows a spinner and its pending label", () => {
    const out = html(h(Button, { variant: "primary", pending: true, pendingLabel: "جارٍ الحفظ…" }, "احفظ"));
    expect(out).toContain("disabled");
    expect(out).toContain('aria-busy="true"');
    expect(out).toContain("mz-spinner");
    expect(out).toContain("جارٍ الحفظ…");
    expect(out).not.toContain("احفظ<");
  });
  it("an idle button shows its icon (decorative) before the label, and no spinner", () => {
    const out = html(h(Button, { icon: "plus" }, "فاتورة جديدة"));
    expect(out).toMatch(/<svg class="mz-icon mz-icon--sm"[^>]*aria-hidden="true"/);
    expect(out).not.toContain("mz-spinner");
  });
  it("a page skeleton is one polite busy status named by its label; its shapes are hidden", () => {
    const out = html(h(PageSkeleton, { variant: "hub", label: "جارٍ تحميل الصفحة" }));
    expect(out).toMatch(/role="status" aria-busy="true"/);
    expect(out).toContain('<span class="mz-sr">جارٍ تحميل الصفحة</span>');
    expect(out).toContain('aria-hidden="true" class="mz-skel-group__body"');
    expect(out).toContain("mz-navcard--skel");
  });
  it("skeleton shapes carry their size classes; a table has a header row and the asked rows", () => {
    expect(html(h(Skeleton, { width: "1/2", height: "title" }))).toContain("mz-skel mz-skel--h-title mz-skel--w-1-2");
    const out = html(h(SkeletonTable, { rows: 3, columns: 2 }));
    expect(out.match(/class="mz-skel-table__row/g)).toHaveLength(4);
  });
  it("the balancing scale is a status with its label; its turning messages are not read twice", () => {
    const out = html(h(BalanceLoader, { label: "لحظة، نوازن أرقامك", messages: ["أ", "ب", "ج", "د"], fullPage: true }));
    expect(out).toContain('class="mz-balance-page"');
    expect(out).toMatch(/role="status" aria-live="polite"/);
    expect(out).toContain('<span class="mz-balance__label">لحظة، نوازن أرقامك</span>');
    expect(out).toContain('mz-balance__msgs mz-balance__msgs--3" aria-hidden="true"');
    expect(out.match(/mz-balance__msg"/g)).toHaveLength(3);
    expect(out).toContain("mz-balance__beam");
    expect(out.match(/mz-balance__pan /g)).toHaveLength(2);
  });
});

describe("cards and facts", () => {
  it("a hub card is one link: icon, title, description and the forward chevron (mirrored in RTL)", () => {
    const out = html(h(NavCardGrid, { label: "المخزون" }, h(NavCard, { href: "/c/inventory/items", icon: "box", title: "الأصناف", description: "ابحث عن صنف" })));
    expect(out).toMatch(/^<nav class="mz-navcards" aria-label="المخزون"><a class="mz-navcard"[^>]* href="\/c\/inventory\/items"/);
    // the link is named by its title alone and described by its description
    const named = out.match(/aria-labelledby="([^"]+)" aria-describedby="([^"]+)"/);
    expect(named).not.toBeNull();
    expect(out).toContain(`<span class="mz-navcard__title"><span id="${named![1]}">الأصناف</span></span>`);
    expect(out).toContain(`<span class="mz-navcard__desc" id="${named![2]}">ابحث عن صنف</span>`);
    expect(out).toContain("mz-icon--flip");
    expect(out.match(/<a /g)).toHaveLength(1);
  });
  it("facts are a description list: each label with its value, a tone class, an optional hint", () => {
    const out = html(h(FactGrid, { columns: 2, items: [
      { label: "العميل", icon: "user", value: "محمد" },
      { label: "المتبقي", value: "6,000", tone: "warn", hint: "يستحق قريباً" },
    ] }));
    expect(out).toMatch(/^<dl class="mz-facts mz-facts--2">/);
    expect(out).toMatch(/<dt class="mz-fact__label"><svg[^>]*>.*<\/svg>العميل<\/dt><dd class="mz-fact__value">محمد<\/dd>/);
    expect(out).toContain('class="mz-fact mz-fact--warn"');
    expect(out).toContain('<dd class="mz-fact__hint">يستحق قريباً</dd>');
  });
  it("a figure with an icon keeps its label and value; the icon sits in its tile", () => {
    const out = html(h(KpiCard, { label: "مبيعات اليوم", value: "0", icon: "trend", testId: "k" }));
    expect(out).toContain('<span class="mz-kpi__head"><span class="mz-kpi__label">مبيعات اليوم</span><span class="mz-kpi__icon">');
    expect(out).toContain('data-testid="k"');
  });
});
