import { createElement } from "react";
import type { ReactElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import { DateInput } from "../DateInput";
import { PrintOnly } from "../layout";

vi.mock("@/lib/hooks/useUiMessages", () => ({
  useUiMessages: () => ({ date: { placeholder: "يوم/شهر/سنة", format: "f", notReal: "n", required: "r", pick: "اختر", before: (d: string) => d, after: (d: string) => d } }),
}));
import { DateFilter } from "../DateFilter";
import { PRINT_REPORT_CLASS, PrintAction, REPORT_PAGE_CSS } from "../PrintAction";

const h = createElement as unknown as (type: unknown, props?: unknown, ...children: unknown[]) => ReactElement;
const DM = { placeholder: "يوم/شهر/سنة", format: "f", notReal: "n", required: "r", pick: "p", before: (d: string) => d, after: (d: string) => d };

describe("DateInput textName (GET filter forms, 9c)", () => {
  it("the visible field carries the name and the day/month/year text; no hidden ISO input", () => {
    const out = html(h(DateInput, { label: "من", value: "2026-11-01", onChange: () => {}, messages: DM, textName: "from", name: "from" }));
    expect(out).toMatch(/<input[^>]*type="text"[^>]*name="from"[^>]*value="01\/11\/2026"/);
    expect(out).not.toContain('type="hidden"');
  });
  it("without textName nothing changes: the hidden ISO input of `name`, no name on the visible field", () => {
    const out = html(h(DateInput, { label: "من", value: "2026-11-01", onChange: () => {}, messages: DM, name: "from" }));
    expect(out).toContain('<input type="hidden" name="from" value="2026-11-01"/>');
    expect(out).not.toMatch(/type="text"[^>]*name=/);
  });
});

describe("DateFilter: a date of a report's GET form", () => {
  it("starts from the URL's value, submits the visible text under its name", () => {
    const out = html(h(DateFilter, { label: "إلى", name: "to", defaultValue: "2026-12-03" }));
    expect(out).toMatch(/name="to"[^>]*value="03\/12\/2026"/);
    expect(out).toContain(">إلى</label>");
  });
  it("an empty URL value is an empty field", () => {
    expect(html(h(DateFilter, { label: "من", name: "from", defaultValue: "" }))).toMatch(/name="from"[^>]*value=""/);
  });
});

describe("report print", () => {
  it("PrintOnly is hidden on screen (mz-print-only), shown on paper", () => {
    expect(html(h(PrintOnly, null, "تقرير"))).toBe('<div class="mz-print-only">تقرير</div>');
  });
  it("PrintAction is one button; the scope is A4 landscape on <html> only while mounted (the effect runs in the browser)", () => {
    expect(html(h(PrintAction, { label: "اطبع" }))).toMatch(/^<button[^>]*type="button"[^>]*>اطبع<\/button>$/);
    expect(PRINT_REPORT_CLASS).toBe("mz-print-report");
    expect(REPORT_PAGE_CSS).toContain("A4 landscape");
  });
});
