import { createElement } from "react";
import type { ReactElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { nativeDatePick } from "@/lib/date/dates";
import { ApprovalDialog } from "../ApprovalDialog";
import { DocumentHeader } from "../DocumentHeader";
import { FormDialog } from "../dialogs";
import { Tabs } from "../Tabs";
import { LiveStatus } from "../states";

const h = createElement as unknown as (type: unknown, props?: unknown, ...children: unknown[]) => ReactElement;

describe("Tabs: links between views of one list, the current one marked", () => {
  const out = html(h(Tabs, {
    label: "التحويلات",
    active: "incoming",
    items: [
      { id: "outgoing", label: "صادرة", href: "/c/inventory/transfers?tab=outgoing" },
      { id: "incoming", label: "واردة", href: "/c/inventory/transfers?tab=incoming", count: 3 },
    ],
  }));
  it("is a named navigation with one link per tab", () => {
    expect(out).toMatch(/^<nav class="mz-tabs mz-no-print" aria-label="التحويلات">/);
    expect(out.match(/<a /g)).toHaveLength(2);
    expect(out).toContain('href="/c/inventory/transfers?tab=outgoing"');
  });
  it("marks only the active tab with aria-current=page (not colour alone: the class adds the underline)", () => {
    expect(out.match(/aria-current="page"/g)).toHaveLength(1);
    expect(out).toMatch(/<a class="mz-tabs__tab is-active"[^>]*aria-current="page"[^>]*>واردة/);
  });
  it("shows a count next to the label when given", () => {
    expect(out).toMatch(/واردة<span class="mz-tabs__count">3<\/span>/);
  });
});

describe("DocumentHeader: number, status, who/when, linked documents", () => {
  const out = html(h(DocumentHeader, {
    eyebrow: "إتلاف",
    title: "ADJ-MAIN-12",
    status: { tone: "posted", label: "منفّذ" },
    timelineLabel: "سجل المستند",
    timeline: [
      { key: "created", label: "أنشأها", who: "store@example.test", when: "03/12/2026 10:15" },
      { key: "posted", label: "نفّذها", who: "manager@example.test", when: "03/12/2026 11:00" },
      { key: "reversed", label: "عُكست" },
    ],
    meta: [{ term: "المخزن", value: "المخزن الرئيسي" }],
    links: [{ label: "مستند العكس ADR-MAIN-3", href: "/c/inventory/write-offs/r1" }],
  }));
  it("has the page heading with the number and a status badge with its word", () => {
    expect(out).toMatch(/<h1 class="mz-h-page">ADJ-MAIN-12<\/h1>/);
    expect(out).toMatch(/<span class="mz-badge mz-badge--posted">منفّذ<\/span>/);
  });
  it("lists the steps in order as a named list, with who and when when known", () => {
    expect(out).toMatch(/<ol class="mz-timeline" aria-label="سجل المستند">/);
    const i = (s: string) => out.indexOf(s);
    expect(i("أنشأها")).toBeLessThan(i("نفّذها"));
    expect(out).toContain("store@example.test");
    expect(out).toContain("03/12/2026 11:00");
    expect(out).toMatch(/<li class="mz-timeline__step"><span class="mz-timeline__label">عُكست<\/span><\/li>/);
  });
  it("links the related document (a reversal and its original)", () => {
    expect(out).toContain('href="/c/inventory/write-offs/r1"');
    expect(out).toContain("مستند العكس ADR-MAIN-3");
  });
  it("shows the document's facts as terms and values", () => {
    expect(out).toMatch(/<dt[^>]*>المخزن<\/dt><dd[^>]*>المخزن الرئيسي<\/dd>/);
  });
});

describe("ApprovalDialog: the approver is chosen and sees what they approve (9b)", () => {
  const base = { open: true, title: "موافقة على الإتلاف", pinLabel: "رمز PIN للمعتمِد", submitLabel: "وافق", cancelLabel: "ألغِ", onApprove: () => {}, onClose: () => {} };
  it("renders the approver choice and the summary before the PIN", () => {
    const out = html(h(ApprovalDialog, {
      ...base,
      approver: { label: "المعتمِد", value: "m2", onChange: () => {}, options: [{ value: "m2", label: "manager@example.test — مدير فرع" }] },
    }, h("p", null, "سكر 5 كيلو")));
    expect(out).toContain(">المعتمِد</label>");
    expect(out).toContain('<option value="m2" selected="">manager@example.test — مدير فرع</option>');
    expect(out.indexOf("سكر 5 كيلو")).toBeLessThan(out.indexOf("رمز PIN للمعتمِد"));
  });
  it("with nobody who can approve: says so and the approve button is off", () => {
    const out = html(h(ApprovalDialog, {
      ...base,
      approver: { label: "المعتمِد", value: "", onChange: () => {}, options: [], emptyMessage: "لا يوجد معتمِد لهذا الفرع" },
    }));
    expect(out).toContain("لا يوجد معتمِد لهذا الفرع");
    expect(out).toMatch(/<button type="submit" class="mz-btn mz-btn--primary" disabled=""/);
  });
  it("the PIN field still has no name and opts out of password managers", () => {
    const out = html(h(ApprovalDialog, { ...base }));
    const pin = /<input[^>]*type="password"[^>]*>/.exec(out)?.[0] ?? "";
    expect(pin).not.toContain("name=");
    expect(pin).toContain('data-1p-ignore="true"');
  });
  it("shows where to set a missing approval PIN right under the PIN field, only when given (nav round N2)", () => {
    const out = html(h(ApprovalDialog, { ...base, pinHelp: h("a", { href: "/c/settings/approval-pin?return=%2Fc%2Fsales%2Fnew" }, "اضبط رمز الموافقات") }));
    expect(out.indexOf("اضبط رمز الموافقات")).toBeGreaterThan(out.indexOf('type="password"'));
    expect(html(h(ApprovalDialog, { ...base }))).not.toContain("approval-pin");
  });
  it("FormDialog without submitDisabled renders the same submit button as before", () => {
    const out = html(h(FormDialog, { open: true, title: "t", onClose: () => {}, onSubmit: () => {}, submitLabel: "احفظ", cancelLabel: "ألغِ" }, "x"));
    expect(out).toContain('<button type="submit" class="mz-btn mz-btn--primary">احفظ</button>');
  });
});

describe("nativeDatePick (m5-1): a day from the platform's picker is checked like a typed one", () => {
  it("a valid day inside the limits is taken", () => {
    expect(nativeDatePick("2026-12-25", { min: "2026-01-01", max: "2026-12-31" })).toEqual({ value: "2026-12-25", text: "25/12/2026", problem: null });
  });
  it("a day outside min/max is shown but not given to the parent, with the problem", () => {
    expect(nativeDatePick("2027-01-02", { max: "2026-12-31" })).toEqual({ value: "", text: "02/01/2027", problem: "max" });
    expect(nativeDatePick("2025-12-31", { min: "2026-01-01" })).toEqual({ value: "", text: "31/12/2025", problem: "min" });
  });
  it("a year still being typed in the native control (0002) is unfinished: no value, no error yet", () => {
    expect(nativeDatePick("0002-12-25", { min: "2026-01-01" })).toEqual({ value: "", text: "25/12/0002", problem: null, unfinished: true });
  });
  it("a cleared picker clears the value; required says so", () => {
    expect(nativeDatePick("", {})).toEqual({ value: "", text: "", problem: null });
    expect(nativeDatePick("", { required: true })).toEqual({ value: "", text: "", problem: "required" });
  });
});

describe("labelHidden: a field inside a table cell keeps its accessible name, the column header shows it", async () => {
  const { TextInput } = await import("../inputs");
  const { QuantityInput } = await import("../QuantityInput");
  const M = { comma: "c", format: "f", grouping: "g", whole: "w", decimals: () => "d" };
  it("the label is screen-reader only and still names the control", () => {
    const out = html(h(TextInput, { label: "ملاحظة — سكر", labelHidden: true, value: "", onChange: () => {} }));
    expect(out).toMatch(/<label for="([^"]+)" class="mz-sr">ملاحظة — سكر<\/label>/);
    expect(html(h(QuantityInput, { label: "الكمية — سكر", labelHidden: true, value: "", onChange: () => {}, messages: M }))).toContain('class="mz-sr">الكمية — سكر</label>');
  });
  it("without it the markup is what the live screens already render", () => {
    expect(html(h(TextInput, { label: "الاسم", value: "", onChange: () => {} }))).toMatch(/<label for="[^"]+" class="mz-field__label">الاسم<\/label>/);
  });
});

describe("DataTable editable: a document's input columns keep a usable width (opt-in)", async () => {
  const { DataTable } = await import("../DataTable");
  const rows = [{ id: "a" }];
  const columns = [{ key: "n", header: "الصنف", kind: "name" as const, cell: () => "سكر" }];
  it("adds its own class only when asked", () => {
    expect(html(h(DataTable, { rows, rowKey: (r: { id: string }) => r.id, columns, editable: true }))).toContain('class="mz-table mz-table--dense mz-table--cards mz-table--edit mz-table--grid-lg"');
    // R48: a table says from which width it is a grid (its columns' floors fit there), cards below it
    expect(html(h(DataTable, { rows, rowKey: (r: { id: string }) => r.id, columns, editable: true, gridFrom: "md" }))).toContain("mz-table--grid-md");
    expect(html(h(DataTable, { rows, rowKey: (r: { id: string }) => r.id, columns }))).toContain('class="mz-table mz-table--dense mz-table--cards"');
  });
});

describe("DataTable column size and mobileOnly (I-8)", async () => {
  const { DataTable } = await import("../DataTable");
  it("a sized column carries its class; a mobile-only column is marked so desktop hides it", () => {
    const out = html(h(DataTable, { rows: [{ id: "a" }], rowKey: (r: { id: string }) => r.id, editable: true, columns: [
      { key: "n", header: "السطر", kind: "name", mobileOnly: true, cell: () => "السطر 1" },
      { key: "d", header: "تاريخ", size: "date", cell: () => "x" },
    ] }));
    expect(out).toMatch(/<th scope="col" class="mz-col-mobile">السطر<\/th>/);
    expect(out).toMatch(/<td class="mz-col-name mz-col-mobile">السطر 1<\/td>/);
    expect(out).toMatch(/<td class="mz-col--date" data-label="تاريخ">x<\/td>/);
  });
});

describe("LiveStatus: a polite status line that stays in the page (R3-1)", () => {
  it("is in the page even when empty, so a message put into it later is announced once", () => {
    expect(html(h(LiveStatus, {}))).toBe('<p class="mz-body mz-live" role="status" aria-live="polite"></p>');
  });
  it("can take focus from a script only (tabIndex -1), never from Tab (M4-1)", () => {
    expect(html(h(LiveStatus, { focusable: true }))).toBe('<p class="mz-body mz-live" role="status" aria-live="polite" tabindex="-1"></p>');
  });
  it("shows its message", () => {
    expect(html(h(LiveStatus, {}, "حُفظت المسودة ADJ-MAIN-12."))).toBe('<p class="mz-body mz-live" role="status" aria-live="polite">حُفظت المسودة ADJ-MAIN-12.</p>');
  });
});
