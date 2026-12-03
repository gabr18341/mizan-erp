import { createElement } from "react";
import type { ReactElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { DataTable } from "../DataTable";
import { DateInput, DateRange } from "../DateInput";

const h = createElement as unknown as (type: unknown, props?: unknown, ...children: unknown[]) => ReactElement;

describe("DataTable totals footer (m3-1)", () => {
  it("the footer carries its own class, so its styles never depend on the base .mz-table tfoot rule", () => {
    const out = html(h(DataTable, {
      rows: [{ id: "a", q: "1" }], rowKey: (r: { id: string }) => r.id,
      columns: [{ key: "n", header: "الصنف", kind: "name", cell: () => "سكر" }, { key: "q", header: "الكمية", kind: "num", cell: (r: { q: string }) => r.q }],
      footer: { n: "الإجمالي", q: "1" },
    }));
    expect(out).toMatch(/<tfoot class="mz-table__foot"><tr class="mz-table__total">/);
  });
});

const DATE_M = { placeholder: "يوم/شهر/سنة", format: "اكتب التاريخ هكذا", notReal: "هذا التاريخ غير موجود", before: (d: string) => `ليس قبل ${d}`, after: (d: string) => `ليس بعد ${d}`, required: "مطلوب", pick: "اختر من التقويم" };

describe("DateInput: typed on any keypad, with the native picker one tap away (C3-2)", () => {
  const out = html(h(DateInput, { label: "تاريخ المستند", value: "2026-12-25", onChange: () => {}, messages: DATE_M, name: "date", min: "2026-01-01", max: "2026-12-31" }));
  it("a visible button opens the picker; its name says which field", () => {
    expect(out).toMatch(/<button[^>]*type="button"[^>]*aria-label="اختر من التقويم — تاريخ المستند"/);
  });
  it("the native picker is a date input with the ISO value and the same min/max, out of the tab order and hidden from screen readers", () => {
    const native = /<input[^>]*type="date"[^>]*>/.exec(out)?.[0] ?? "";
    expect(native).toContain('value="2026-12-25"');
    expect(native).toContain('min="2026-01-01"');
    expect(native).toContain('max="2026-12-31"');
    expect(native).toContain('tabindex="-1"');
    expect(native).toContain('aria-hidden="true"');
    expect(native).not.toContain("name=");
  });
  it("the form receives the ISO value under `name`", () => {
    expect(out).toMatch(/<input[^>]*type="hidden"[^>]*name="date"[^>]*value="2026-12-25"|<input[^>]*type="hidden"[^>]*value="2026-12-25"[^>]*name="date"/);
  });
  it("the label points at the typed field and no error is shown before the person leaves the field", () => {
    expect(out).toMatch(/<label for="([^"]+)"[^>]*>تاريخ المستند<\/label>/);
    const id = /<label for="([^"]+)"/.exec(out)?.[1];
    expect(out).toContain(`id="${id}" type="text"`);
    expect(out).not.toContain('aria-invalid="true"');
  });
  it("a server error is shown at once and described-by links it", () => {
    const err = html(h(DateInput, { label: "التاريخ", value: "", onChange: () => {}, messages: DATE_M, error: "السنة مقفلة" }));
    expect(err).toContain('aria-invalid="true"');
    const note = /aria-describedby="([^"]+)"/.exec(err)?.[1];
    expect(err).toMatch(new RegExp(`id="${note}"[^>]*role="alert"[^>]*>السنة مقفلة`));
  });
  it("DateRange: the end date before the start is refused with the range message", () => {
    const r = html(h(DateRange, { from: "2026-12-10", to: "2026-12-05", onChange: () => {}, fromLabel: "من", toLabel: "إلى", invalidMessage: "تاريخ البداية بعد تاريخ النهاية", messages: DATE_M }));
    expect(r).toContain("تاريخ البداية بعد تاريخ النهاية");
  });
});
