import { readFileSync } from "node:fs";
import { createTranslator } from "next-intl";
import { createElement } from "react";
import type { ReactElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { PENDING_STALL_MS, dialogLocked, startStallTimer } from "../dialog-model";
import { ItemPicker } from "../ItemPicker";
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

// m3-3: the shared components hold no sentence; texts come from i18n (`ui` namespace through useUiMessages), with Arabic plurals.
describe("no hard-coded sentence in the shared components (m3-3)", () => {
  it.each(["DataTable", "ItemPicker", "LineItemsGrid", "QuantityInput", "DateInput", "dialogs", "Dialog"])("%s.tsx has no Arabic text", (name) => {
    const src = readFileSync(`src/components/ui/${name}.tsx`, "utf8").replace(/\/\/.*$|\/\*[\s\S]*?\*\//gm, "");
    expect(src).not.toMatch(/[؀-ۿ]/);
  });
});

describe("ui messages agree with the number (Arabic plurals, m3-3)", () => {
  const t = createTranslator({ locale: "ar", messages: ar as never, namespace: "ui" } as never) as unknown as (k: string, v?: Record<string, number>) => string;
  const te = createTranslator({ locale: "en", messages: en as never, namespace: "ui" } as never) as unknown as (k: string, v?: Record<string, number>) => string;
  it.each([
    ["table.errorSummary", 1, "في سطر واحد خطأ"], ["table.errorSummary", 2, "في سطرين خطأ"], ["table.errorSummary", 3, "في 3 أسطر أخطاء"],
    ["table.errorSummary", 11, "في 11 سطراً أخطاء"], ["table.errorSummary", 100, "في 100 سطر أخطاء"],
    ["picker.count", 1, "نتيجة واحدة"], ["picker.count", 2, "نتيجتان"], ["picker.count", 3, "3 نتائج"], ["picker.count", 11, "11 نتيجة"],
    ["grid.added", 2, "سطران"], ["grid.added", 3, "3 أسطر"], ["grid.added", 11, "11 سطراً"],
    ["grid.removed", 0, "لم يبقَ"], ["grid.removed", 1, "سطر واحد"], ["grid.removed", 11, "11 سطراً"],
    ["quantity.decimals", 3, "3 خانات"], ["quantity.decimals", 2, "خانتان"],
  ] as const)("%s(%i) says %j", (key, count, text) => {
    expect(t(key, { count, n: count })).toContain(text);
  });
  it("English has its own plural forms", () => {
    expect(te("table.errorSummary", { count: 1 })).toBe("1 line has an error");
    expect(te("picker.count", { count: 2 })).toBe("2 results");
  });
});

// m3-7: a live region is announced when its text changes, not reliably when it is inserted with its text.
describe("ItemPicker keeps one status node in the page (m3-7)", () => {
  const base = { label: "الصنف", onQueryChange: () => {}, onPick: () => {}, loadingLabel: "تحميل", emptyLabel: "لا نتائج", countLabel: (n: number) => `${n} نتائج` };
  const status = (out: string) => out.match(/<[^>]*role="status"[^>]*>[^<]*</g) ?? [];
  it("closed: the status node is there, empty", () => {
    const out = html(h(ItemPicker, { ...base, query: "", options: [] }));
    expect(status(out)).toHaveLength(1);
    expect(status(out)[0]).toMatch(/>$|><$/);
  });
  it("open with results: the same single node carries the count", () => {
    const out = html(h(ItemPicker, { ...base, query: "سك", open: true, options: [{ id: "1", primary: "سكر" }, { id: "2", primary: "سكر ناعم" }] }));
    expect(status(out)).toHaveLength(1);
    expect(status(out)[0]).toContain("2 نتائج");
  });
});

describe("a pending dialog whose request never answers (m3-5)", () => {
  it("the stall timer fires once after the timeout and can be cancelled", () => {
    vi.useFakeTimers();
    let fired = 0;
    const stop = startStallTimer(PENDING_STALL_MS, () => fired++);
    vi.advanceTimersByTime(PENDING_STALL_MS - 1);
    expect(fired).toBe(0);
    vi.advanceTimersByTime(1);
    expect(fired).toBe(1);
    stop();
    const stop2 = startStallTimer(PENDING_STALL_MS, () => fired++);
    stop2();
    vi.advanceTimersByTime(PENDING_STALL_MS * 2);
    expect(fired).toBe(1);
    vi.useRealTimers();
  });
  it("a stalled dialog can be closed; a pending one cannot", () => {
    expect(dialogLocked(true, false)).toBe(true);
    expect(dialogLocked(true, true)).toBe(false);
    expect(dialogLocked(false, false)).toBe(false);
    expect(PENDING_STALL_MS).toBe(60_000);
  });
});
