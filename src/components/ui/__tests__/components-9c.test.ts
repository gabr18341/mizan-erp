import { createElement } from "react";
import type { ReactElement, ReactNode } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import { DateInput } from "../DateInput";
import { PrintDocument, PrintReportHeader, PrintTable } from "../PrintDocument";
import { pageNumberCss } from "../use-print-scope";
import { printCompany } from "@/lib/print/company";

vi.mock("@/lib/hooks/useUiMessages", () => ({
  useUiMessages: () => ({ date: { placeholder: "يوم/شهر/سنة", format: "f", notReal: "n", required: "r", pick: "اختر", before: (d: string) => d, after: (d: string) => d } }),
}));
import { DateFilter } from "../DateFilter";
import { PAPER_CSS, PRINT_DOCUMENT_CLASS, PRINT_REPORT_CLASS, PrintAction } from "../PrintAction";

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
  const company = printCompany({ name: "النيل", legal_name: "شركة النيل المحدودة", tax_number: "300", city: "الخرطوم", phone: "0912" }, { en: false });
  const labels = { taxNumber: "الرقم الضريبي", commercialRegistration: "السجل التجاري", number: "الرقم", branch: "الفرع", status: "الحالة", phone: "الهاتف", address: "العنوان" };
  it("a report's print header is on paper only and carries the letterhead, the title and the scope", () => {
    const out = html(h(PrintReportHeader, { company, labels, title: "ميزان المراجعة", scope: [{ term: "الفترة", value: "نوفمبر" }] }));
    expect(out).toMatch(/^<div class="mz-pd-report"/);
    expect(out).toContain("شركة النيل المحدودة");
    expect(out).toContain("ميزان المراجعة");
    expect(out).toContain("نوفمبر");
    expect(out).not.toContain("<img");
  });
  it("a document prints on paper only unless `screen`; the logo shows only when there is one; the tax number is labelled", () => {
    const paper = html(h(PrintDocument, { data: { title: "بيانات", rows: [] }, company, labels, title: "أمر شراء", number: "PO-1" }));
    expect(paper).toMatch(/^<article class="mz-pd mz-pd--paper"/);
    expect(paper).not.toContain("<img");
    expect(paper).toContain('data-testid="print-tax-number"');
    const screen = html(h(PrintDocument, { data: { title: "بيانات", rows: [] }, company, labels, title: "فاتورة", number: "INV-1", screen: true, logo: "data:image/png;base64,AA==" }));
    expect(screen).toMatch(/^<article class="mz-pd mz-pd--screen"/);
    expect(screen).toContain('<img class="mz-pd__logo"');
    expect(screen).toMatch(/<h1[^>]*>فاتورة/);
  });
  it("a print table numbers its rows and leaves hidden columns out", () => {
    type R = { id: string; n: string };
    const out = html(h(PrintTable<R>, { label: "أصناف", rows: [{ id: "a", n: "أسمنت" }], rowKey: (r: R) => r.id, numbered: true,
      columns: [{ key: "n", header: "الصنف", cell: (r: R) => r.n }, { key: "x", header: "مخفي", hidden: true, cell: () => "x" }] }));
    expect(out).toContain("أسمنت");
    expect(out).not.toContain("مخفي");
    expect(out).toMatch(/<td[^>]*>1<\/td>/);
  });
  it("a document that is not in force says so across the sheet; one in force has no mark", () => {
    const doc = (tone: "ok" | "draft" | "void") => html(h(PrintDocument, { data: { title: "بيانات", rows: [] }, company, labels, title: "فاتورة", number: "INV-1", status: { label: "ملغاة", tone } }));
    expect(doc("void")).toContain('<div class="mz-pd__mark" aria-hidden="true"><span style="font-size:84pt">ملغاة</span></div>');
    expect(doc("draft")).toContain("mz-pd__mark");
    expect(doc("ok")).not.toContain("mz-pd__mark");
    expect(html(h(PrintDocument, { data: { title: "بيانات", rows: [] }, company, labels, title: "فاتورة" }))).not.toContain("mz-pd__mark");
  });
  it("the totals and signatures stand in one group with the last two lines, after the closing row, and are written once", () => {
    const rows = ["a", "b", "c"].map((id) => ({ id }));
    const out = html(h(PrintDocument, { data: { title: "بيانات", rows: [] }, company, labels, title: "قيد", totals: [{ term: "المجموع", value: "645" }], signatures: ["أعدّه"], footer: "ميزان" },
      (close: ReactNode) => h(PrintTable<{ id: string }>, { label: "l", rows, rowKey: (r: { id: string }) => r.id, numbered: true, foot: { x: "ختام" }, close,
        columns: [{ key: "x", header: "س", cell: (r: { id: string }) => r.id }] })));
    const [lines, tail] = out.split('<tbody class="mz-pd-table__tail">');
    expect(lines).toContain('<td class="mz-pd-table__no">1</td><td>a</td>');
    expect(lines).not.toContain("<td>b</td>");
    expect(tail).toMatch(/>2<\/td><td>b<\/td>.*>3<\/td><td>c<\/td>.*ختام.*mz-pd-table__close.*المجموع.*أعدّه.*ميزان/);
    expect(out.split("المجموع")).toHaveLength(2);
    expect(out).not.toContain("<tfoot"); // a tfoot is drawn again at the foot of every sheet: the total of the whole under a part of the lines
  });
  it("what a sheet says beside its page number cannot leave its CSS string", () => {
    expect(pageNumberCss("ar", "ملغاة · INV-7")).toContain('content: "\u2068ملغاة · INV-7\u2069 · صفحة " counter(page)');
    expect(pageNumberCss("ar", 'x"; } body { display: none } \\ </style>\n')).toMatch(/^@bottom-center \{ content: "\u2068x ; \} body \{ display: none \} {3,}\/style *\u2069 · صفحة " counter/);
  });
  it("page numbers follow the page's language", () => {
    expect(pageNumberCss("ar")).toContain('"صفحة " counter(page) " من " counter(pages)');
    expect(pageNumberCss("en")).toContain('"Page " counter(page) " of " counter(pages)');
  });
  it("PrintAction is one button; the scope is A4 landscape on <html> only while mounted (the effect runs in the browser)", () => {
    expect(html(h(PrintAction, { label: "اطبع" }))).toMatch(/^<button[^>]*type="button"[^>]*>اطبع<\/button>$/);
    expect(PRINT_REPORT_CLASS).toBe("mz-print-report");
    expect(PAPER_CSS["a4-landscape"]).toContain("A4 landscape");
    expect(PAPER_CSS.a4).toContain("A4 portrait");
    expect(PRINT_DOCUMENT_CLASS).toBe("mz-print-doc");
  });
});
