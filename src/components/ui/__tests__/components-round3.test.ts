import { createElement } from "react";
import type { ReactElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { comboAction } from "../combobox-model";
import { DataTable } from "../DataTable";
import { DateInput, DateRange } from "../DateInput";
import { ItemPicker } from "../ItemPicker";
import { LineItemsGrid } from "../LineItemsGrid";
import { focusAfterRemove, activeFor } from "../line-grid-model";
import { Switch } from "../inputs";

const h = createElement as unknown as (type: unknown, props?: unknown, ...children: unknown[]) => ReactElement;

describe("LineItemsGrid focus rules (m2-1)", () => {
  it("after removing a line, focus goes to the line that took its place", () => {
    expect(focusAfterRemove(1, 3)).toBe(1);
    expect(focusAfterRemove(0, 2)).toBe(0);
  });
  it("after removing the last line, focus goes to the new last line", () => {
    expect(focusAfterRemove(2, 2)).toBe(1);
  });
  it("after removing the only line, focus goes to the add button", () => {
    expect(focusAfterRemove(0, 0)).toBe("add");
  });
});

describe("LineItemsGrid markup", () => {
  type L = { id: string; item: string };
  const base = {
    rows: [{ id: "a", item: "سكر" }], rowKey: (l: L) => l.id, columns: [{ key: "item", header: "الصنف", kind: "name", cell: (l: L) => l.item }],
    onAdd: () => {}, onRemove: () => {}, addLabel: "أضف سطراً", removeLabel: (l: L) => `احذف ${l.item}`, removeHeader: "حذف",
  };
  it("has a polite live region for add/remove announcements", () => {
    const out = html(h(LineItemsGrid, base));
    expect(out).toMatch(/<div[^>]*role="status"[^>]*aria-live="polite"/);
  });
  it("the remove column header is the given removeHeader, never the add label (m2-2)", () => {
    const out = html(h(LineItemsGrid, base));
    expect(out).toMatch(/<th[^>]*><span class="mz-sr">حذف<\/span>/);
  });
});

describe("ItemPicker (m2-5)", () => {
  const opts = [{ id: "1", primary: "سكر" }, { id: "2", primary: "أرز" }];
  const base = { label: "الصنف", query: "س", onQueryChange: () => {}, options: opts, onPick: () => {}, loadingLabel: "جارٍ البحث", emptyLabel: "لا نتائج", countLabel: (n: number) => `${n} نتائج`, open: true };
  it("announces how many results there are", () => {
    const out = html(h(ItemPicker, base));
    expect(out).toMatch(/role="status"[^>]*>[^<]*2/);
  });
  it("a highlight belongs to the results it was made on: other results start with none", () => {
    expect(activeFor(1, "1|2", "1|2")).toBe(1);
    expect(activeFor(1, "1|2", "3|4")).toBe(-1);
    expect(activeFor(1, "1|2", "1")).toBe(-1);
  });
  it("Escape is only prevented when the list is open (so it can still close a dialog around the picker)", () => {
    expect(comboAction("Escape", { open: false, active: -1, count: 2, query: "س" }).prevent).toBe(false);
    expect(comboAction("Escape", { open: true, active: -1, count: 2, query: "س" }).prevent).toBe(true);
  });
});

describe("DataTable totals and errors (m2-6)", () => {
  type R = { id: string; a: string; b: string };
  const cols = [{ key: "a", header: "الصنف", kind: "name", cell: (r: R) => r.a }, { key: "b", header: "الكمية", kind: "num", cell: (r: R) => r.b }, { key: "c", header: "ملاحظة", cell: () => "" }];
  const rows: R[] = [{ id: "1", a: "x", b: "1" }, { id: "2", a: "y", b: "2" }];
  it("a totals cell with no content has no mobile label (no label printed for an empty cell)", () => {
    const out = html(h(DataTable, { columns: cols, rows, rowKey: (r: R) => r.id, footer: { a: "الإجمالي", b: "3" } }));
    const foot = out.slice(out.indexOf("<tfoot"));
    expect(foot).toContain('data-label="الكمية"');
    expect(foot).not.toContain('data-label="ملاحظة"');
  });
  it("row errors are one summary alert, and each row is described by its own error (not role=alert on every row)", () => {
    const out = html(h(DataTable, { columns: cols, rows, rowKey: (r: R) => r.id, rowError: () => "مطلوب", errorSummary: (n: number) => `${n} أخطاء` }));
    expect((out.match(/role="alert"/g) ?? []).length).toBe(1);
    expect((out.match(/<tr[^>]*aria-describedby="[^"]+"/g) ?? []).length).toBe(2);
  });
  it("no summary alert when nothing is wrong", () => {
    expect(html(h(DataTable, { columns: cols, rows, rowKey: (r: R) => r.id }))).not.toContain('role="alert"');
  });
});

const DATE_M = { placeholder: "يوم/شهر/سنة", format: "اكتب التاريخ", notReal: "غير موجود", before: (d: string) => `ليس قبل ${d}`, after: (d: string) => `ليس بعد ${d}`, required: "مطلوب", pick: "اختر من التقويم" };

describe("DateInput shows day/month/year whatever the browser's locale (value stays ISO)", () => {
  it("the typed field is a text field showing dd/mm/yyyy, not a locale-formatted native date input", () => {
    const out = html(h(DateInput, { label: "التاريخ", value: "2026-12-31", onChange: () => {}, messages: DATE_M }));
    const typed = /<input[^>]*class="mz-field__input"[^>]*>/.exec(out)?.[0] ?? "";
    expect(typed).toContain('type="text"');
    expect(typed).toContain('value="31/12/2026"');
    expect(typed).toContain('dir="ltr"');
    expect(typed).toContain('inputMode="numeric"');
    expect(typed).toContain('placeholder="يوم/شهر/سنة"');
  });
  it("an empty value shows an empty field", () => {
    expect(html(h(DateInput, { label: "التاريخ", value: "", onChange: () => {}, messages: DATE_M }))).toMatch(/class="mz-field__input"[^>]*value=""/);
  });
  it("DateRange carries a hint, required and a server error per field (m2-16)", () => {
    const out = html(h(DateRange, { from: "2026-12-01", to: "2026-12-05", onChange: () => {}, fromLabel: "من", toLabel: "إلى", invalidMessage: "x", hint: "حدد الفترة", required: true, fromError: "خطأ من", toError: "خطأ إلى", messages: DATE_M }));
    expect(out).toContain("حدد الفترة");
    expect(out).toContain("خطأ من");
    expect(out).toContain("خطأ إلى");
    expect((out.match(/required/g) ?? []).length).toBeGreaterThanOrEqual(2);
  });
});

describe("Switch hint is linked (m2-15)", () => {
  it("the switch is described by its hint", () => {
    const out = html(h(Switch, { label: "ت", hint: "يؤثر على كل المخازن", checked: false, onChange: () => {} }));
    const id = /aria-describedby="([^"]+)"/.exec(out)?.[1];
    expect(id).toBeTruthy();
    expect(out).toContain(`id="${id}"`);
  });
});
