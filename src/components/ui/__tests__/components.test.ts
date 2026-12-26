import { createElement } from "react";
import type { ReactElement, ReactNode } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { Alert, ErrorAlert } from "../Alert";
import { InDialog } from "../Raised";
import { ApprovalDialog } from "../ApprovalDialog";
import { Button } from "../Button";
import { DataTable } from "../DataTable";
import type { Column } from "../DataTable";
import { FileInput, acceptsFile } from "../FileInput";
import { Checkbox, CellInput, NumberInput, RadioGroup, Select, TextInput } from "../inputs";
import { Actions, Columns, FilterBar, Grow, Panel, PrintPreview, Row, Stack } from "../layout";
import { Link } from "../Link";
import { Chip, DescriptionList, List, ListItem } from "../List";
import { Pagination } from "../Pagination";
import { EmptyState, LoadingState } from "../states";
import { Tag } from "../Tag";
import { SrOnly, Text, PageHeader } from "../text";
import { Tree } from "../Tree";

// Loosely typed on purpose: these tests check rendered markup, and positional children keep the cases short.
const h = createElement as unknown as (type: unknown, props?: unknown, ...children: unknown[]) => ReactElement;

describe("layout", () => {
  it("Stack, Row, Actions, Columns, Panel, FilterBar and Grow render their documented classes", () => {
    expect(html(h(Stack, { gap: "lg", noPrint: true }, "x"))).toContain('class="mz-stack mz-stack--lg mz-no-print"');
    expect(html(h(Stack, null, "x"))).toContain('class="mz-stack"');
    expect(html(h(Row, null, "x"))).toContain('class="mz-row"');
    expect(html(h(Actions, null, "x"))).toContain("mz-actions");
    expect(html(h(Columns, null, "x"))).toContain("mz-grid-2");
    expect(html(h(Panel, null, "x"))).toContain("mz-unit-box");
    expect(html(h(FilterBar, null, "x"))).toContain("mz-filters");
    expect(html(h(Grow, { basis: 280 }, "x"))).toContain("flex:1 1 280px");
    expect(html(h(PrintPreview, null, "x"))).toContain("mz-label-preview");
  });
  it("passes data attributes through but never a class", () => {
    expect(html(h(Stack, { "data-testid": "s" } as never, "x"))).toContain('data-testid="s"');
  });
});

describe("text", () => {
  it("Text picks the element and class by variant", () => {
    expect(html(h(Text, null, "a"))).toBe('<p class="mz-body">a</p>');
    expect(html(h(Text, { variant: "meta" }, "a"))).toBe('<p class="mz-meta">a</p>');
    expect(html(h(Text, { variant: "code" }, "a"))).toBe('<span class="mz-code">a</span>');
    expect(html(h(Text, { variant: "meta", as: "span", testId: "t" }, "a"))).toBe('<span class="mz-meta" data-testid="t">a</span>');
  });
  it("SrOnly hides visually but stays readable", () => {
    expect(html(h(SrOnly, null, "اسم"))).toBe('<span class="mz-sr">اسم</span>');
  });
  it("PageHeader has one h1 with the eyebrow above, the intro below and actions", () => {
    const out = html(h(PageHeader, { eyebrow: "المخزون", title: "الأصناف", intro: "مقدمة", actions: h(Button, null, "جديد") }));
    expect(out).toMatch(/mz-eyebrow.*المخزون.*<h1 class="mz-h-page">الأصناف<\/h1>.*mz-body.*مقدمة.*mz-row.*جديد/);
    expect(html(h(PageHeader, { title: "x", noPrint: true }))).toContain("mz-no-print");
  });
});

describe("Link, Tag, Alert", () => {
  it("Link is a text link; tap enlarges the target", () => {
    expect(html(h(Link, { href: "/a" }, "x"))).toContain('class="mz-link"');
    expect(html(h(Link, { href: "/a", tap: true }, "x"))).toContain("mz-link--tap");
  });
  it("Tag renders a small label", () => {
    expect(html(h(Tag, null, "موزون"))).toBe('<span class="mz-tag">موزون</span>');
  });
  it("Alert maps tones; errors are announced as alerts, the rest as status", () => {
    expect(html(h(Alert, { tone: "error" }, "x"))).toContain('role="alert"');
    expect(html(h(Alert, { tone: "warning" }, "x"))).toContain("mz-banner--warn");
    expect(html(h(Alert, { tone: "success" }, "x"))).toContain('role="status"');
    expect(html(h(Alert, null, "x"))).toContain("mz-banner--info");
  });
  it("Alert shows its action", () => {
    expect(html(h(Alert, { action: h(Link, { href: "/p" }, "راجع") }, "x"))).toContain("راجع");
  });
  it("ErrorAlert renders nothing without an error", () => {
    expect(html(h(ErrorAlert, { error: null }))).toBe("");
    expect(html(h(ErrorAlert, { error: undefined }))).toBe("");
    // T014-2: in a dialog it is said there; on a page it is a note of the notification centre (e2e/notifications.spec.ts)
    expect(html(h(InDialog.Provider, { value: true }, h(ErrorAlert, { error: "تعذّر" })))).toContain("تعذّر");
  });
});

describe("Button pending", () => {
  it("is disabled and busy while pending and shows the pending label", () => {
    const out = html(h(Button, { pending: true, pendingLabel: "جارٍ…" }, "احفظ"));
    expect(out).toContain("disabled");
    expect(out).toContain('aria-busy="true"');
    expect(out).toContain("جارٍ…");
    expect(out).not.toContain("احفظ");
  });
  it("is unchanged when not pending (existing screens keep their markup)", () => {
    expect(html(h(Button, { variant: "primary" }, "احفظ"))).toBe('<button type="button" class="mz-btn mz-btn--primary">احفظ</button>');
  });
});

describe("inputs", () => {
  it("TextInput labels the control and shows the error as an alert linked by aria-describedby", () => {
    const out = html(h(TextInput, { label: "الاسم", error: "مطلوب", value: "", onChange: () => {} }));
    expect(out).toMatch(/<label[^>]*>الاسم<\/label>/);
    expect(out).toContain('aria-invalid="true"');
    expect(out).toContain('role="alert"');
    expect(out).toContain("aria-describedby");
  });
  it("NumberInput is left-to-right with the decimal keypad; integer uses the numeric keypad", () => {
    expect(html(h(NumberInput, { label: "n", value: "", onChange: () => {} }))).toMatch(/dir="ltr"/);
    expect(html(h(NumberInput, { label: "n", value: "", onChange: () => {} }))).toContain('inputMode="decimal"');
    expect(html(h(NumberInput, { label: "n", integer: true, value: "", onChange: () => {} }))).toContain('inputMode="numeric"');
  });
  it("Select renders options from data", () => {
    const out = html(h(Select, { label: "s", value: "b", onChange: () => {}, options: [{ value: "a", label: "أ" }, { value: "b", label: "ب" }] }));
    expect(out).toContain('<option value="a">أ</option>');
    expect(out).toContain("<select");
  });
  it("Checkbox is a labelled checkbox and shows its error", () => {
    const out = html(h(Checkbox, { label: "نشط", checked: true, onChange: () => {}, error: "خطأ" }));
    expect(out).toContain('type="checkbox"');
    expect(out).toContain("نشط");
    expect(out).toContain("خطأ");
  });
  it("RadioGroup is a fieldset with a legend and one radio per option", () => {
    const out = html(h(RadioGroup, { legend: "النوع", name: "k", value: "a", onChange: () => {}, options: [{ value: "a", label: "أ" }, { value: "b", label: "ب" }], errors: ["خطأ", undefined] }));
    expect(out).toContain("<legend");
    expect(out.match(/type="radio"/g)).toHaveLength(2);
    expect(out).toContain("checked");
    expect(out.match(/role="alert"/g)).toHaveLength(1);
  });
  it("CellInput always carries an accessible name and marks an invalid cell", () => {
    const out = html(h(CellInput, { label: "سعر قطاعي — حبة", invalid: true, value: "1", onChange: () => {} }));
    expect(out).toContain('aria-label="سعر قطاعي — حبة"');
    expect(out).toContain('aria-invalid="true"');
  });
});

describe("FileInput", () => {
  const messages = { drop: "اسحب الملف وأفلته هنا", or: "أو", release: "أفلت الملف لإرفاقه", wrongType: "نوع غير مقبول", oneFile: "ملف واحد فقط" };
  const props = { label: "الملف", buttonLabel: "اختر ملفاً", statusText: "لا ملف", loadingHint: "جارٍ التجهيز", messages, onFile: () => {} };
  it("is disabled before hydration with the hint, and shows the localized button instead of the browser's text", () => {
    const out = html(h(FileInput, props));
    expect(out).toMatch(/<input[^>]*type="file"[^>]*disabled/);
    expect(out).toContain("جارٍ التجهيز");
    expect(out).toContain("اختر ملفاً");
    expect(out).toContain("لا ملف");
    expect(out).toContain("mz-file-native");
  });
  it("the whole drop zone is a label of the input (clicking it opens the chooser); the input is named by the field label and button", () => {
    const out = html(h(FileInput, props));
    const id = out.match(/<input id="([^"]+)"/)?.[1];
    expect(id).toBeTruthy();
    expect(out).toMatch(new RegExp(`<label for="${id}" class="mz-drop[^"]*"`));
    expect(out).toContain(`aria-labelledby="${id}-label ${id}-btn"`);
    expect(out).toContain("اسحب الملف وأفلته هنا");
  });
  it("says what is accepted under the zone", () => {
    const out = html(h(FileInput, { ...props, acceptHint: "ملف CSV أو Excel" }));
    expect(out).toContain("ملف CSV أو Excel");
    expect(out).toMatch(/aria-describedby="[^"]+-note"/);
  });
  it("acceptsFile checks a dropped file against accept (extensions, wildcards, exact types)", () => {
    expect(acceptsFile({ name: "Stock.XLSX", type: "" }, ".csv,.xlsx")).toBe(true);
    expect(acceptsFile({ name: "photo.png", type: "image/png" }, ".csv,.xlsx")).toBe(false);
    expect(acceptsFile({ name: "logo.webp", type: "image/webp" }, "image/*")).toBe(true);
    expect(acceptsFile({ name: "bill.pdf", type: "application/pdf" }, "image/png, application/pdf")).toBe(true);
    expect(acceptsFile({ name: "x.exe", type: "" }, undefined)).toBe(true);
  });
});

type Row_ = { id: string; name: string; qty: number; secret: string; off?: boolean };
const rows: Row_[] = [{ id: "1", name: "سكر", qty: 3, secret: "COST-1" }, { id: "2", name: "أرز", qty: 5, secret: "COST-2", off: true }];
const cols = (hidden: boolean): Column<Row_>[] => [
  { key: "name", header: "الاسم", kind: "name", cell: (r) => r.name },
  { key: "qty", header: "الكمية", kind: "num", cell: (r: Row_) => String(r.qty), cellTone: (r: Row_) => (r.qty > 4 ? "bad" : undefined) },
  { key: "cost", header: "التكلفة", hidden, cell: (r: Row_) => r.secret },
  { key: "act", header: "إجراءات", kind: "actions", cell: () => h(Button, null, "عدّل") },
];
describe("DataTable", () => {
  it("renders headers and cells with the mobile-card labels", () => {
    const out = html(h(DataTable, { columns: cols(false), rows, rowKey: (r: Row_) => r.id }));
    expect(out).toContain("mz-table--cards");
    expect(out).toContain('<th scope="col" class="mz-num">الكمية</th>');
    expect(out).toContain('<td class="mz-col-name">سكر</td>');
    expect(out).toContain('data-label="الكمية"');
    expect(out).toContain('data-label="التكلفة"');
  });
  it("a hidden column is not rendered at all: neither its header nor any of its data", () => {
    const out = html(h(DataTable, { columns: cols(true), rows, rowKey: (r: Row_) => r.id }));
    expect(out).not.toContain("التكلفة");
    expect(out).not.toContain("COST-1");
    expect(out).not.toContain("COST-2");
  });
  it("marks inactive rows, bad rows and bad cells; the actions header is for screen readers", () => {
    const out = html(h(DataTable, { columns: cols(false), rows, rowKey: (r: Row_) => r.id, rowState: (r: Row_) => (r.off ? "inactive" : undefined) }));
    expect(out).toContain('class="is-inactive"');
    expect(out).toContain("mz-num mz-cell-bad");
    expect(out).toContain('<span class="mz-sr">إجراءات</span>');
    expect(html(h(DataTable, { columns: cols(false), rows, rowKey: (r: Row_) => r.id, rowState: () => "bad" }))).toContain('class="is-bad"');
  });
  it("cards={false} keeps a plain grid; rowHeader renders th scope=row", () => {
    const out = html(h(DataTable, { cards: false, columns: [{ key: "n", header: "الوحدة", rowHeader: true, cell: (r: Row_) => r.name }], rows, rowKey: (r: Row_) => r.id }));
    expect(out).not.toContain("mz-table--cards");
    expect(out).toContain('<th scope="row">سكر</th>');
  });
  it("passes test ids to rows and cells", () => {
    const out = html(h(DataTable, { columns: [{ key: "n", header: "ن", cell: (r: Row_) => r.name, cellTestId: (r: Row_) => `c-${r.id}` }], rows, rowKey: (r: Row_) => r.id, rowAttrs: (r: Row_) => ({ "data-testid": `row-${r.id}` }) }));
    expect(out).toContain('data-testid="row-1"');
    expect(out).toContain('data-testid="c-2"');
  });
});

describe("lists, tree, states, pagination", () => {
  it("List variants and ListItem", () => {
    expect(html(h(List, null, h(ListItem, null, "a")))).toBe('<ul class="mz-list"><li>a</li></ul>');
    expect(html(h(List, { variant: "results" }, "x"))).toContain("mz-results");
    expect(html(h(List, { variant: "chips" }, "x"))).toContain("mz-chips");
  });
  it("DescriptionList pairs terms with values", () => {
    const out = html(h(DescriptionList, { items: [{ term: "متوسط", value: "5" }] }));
    expect(out).toMatch(/<dt[^>]*>متوسط<\/dt><dd[^>]*>5<\/dd>/);
  });
  it("Chip has a named remove button", () => {
    const out = html(h(Chip, { removeLabel: "احذف 123", onRemove: () => {} }, "123"));
    expect(out).toContain('aria-label="احذف 123"');
  });
  it("Tree indents by depth, bolds the roots and mutes inactive rows", () => {
    const out = html(h(Tree, { rows: [
      { id: "a", depth: 0, label: "سكر" },
      { id: "b", depth: 2, label: "حلوى", inactive: true, after: "موقوف", actions: h(Button, null, "عدّل") },
    ] }));
    expect(out).toContain("padding-inline-start:0px");
    expect(out).toContain("padding-inline-start:40px");
    expect(out).toContain("mz-tree__group");
    expect(out).toContain("is-inactive");
    expect(out).toContain("موقوف");
  });
  it("EmptyState shows its sentence and action; LoadingState is a polite status", () => {
    expect(html(h(EmptyState, { action: h(Button, null, "أضف") }, "لا أصناف"))).toMatch(/لا أصناف.*أضف/);
    expect(html(h(LoadingState, null, "جارٍ"))).toContain('role="status"');
  });
  it("Pagination hides itself when there is nothing to page, otherwise shows the links", () => {
    expect(html(h(Pagination, { firstHref: null, nextHref: null, firstLabel: "الأول", nextLabel: "التالي" }))).toBe("");
    const out = html(h(Pagination, { firstHref: "/a", nextHref: "/b", firstLabel: "الأول", nextLabel: "التالي" }));
    expect(out).toContain('href="/a"');
    expect(out).toContain('href="/b"');
  });
});

describe("ApprovalDialog", () => {
  it("is closed until opened; when open it has a password PIN field with the numeric keypad", () => {
    const base = { title: "موافقة المدير", pinLabel: "الرمز السري", submitLabel: "وافق", cancelLabel: "إلغاء", onApprove: () => {}, onClose: () => {} };
    const closed = html(h(ApprovalDialog, { ...base, open: false }));
    expect(closed).not.toContain("الرمز السري");
    // the dialog body is only rendered while open (see Dialog); the markup of the dialog element itself is always there
    expect(closed).toContain("<dialog");
    const open = html(h(ApprovalDialog, { ...base, open: true, description: "خصم فوق الحد", error: "الرمز غير صحيح" }));
    expect(open).toMatch(/<input[^>]*type="password"[^>]*/);
    expect(open).toContain('inputMode="numeric"');
    expect(open).toContain("خصم فوق الحد");
    expect(open).toContain("الرمز غير صحيح");
    expect(open).toContain("وافق");
  });
});

describe("existing components keep their markup", () => {
  it("Banner via Alert is what Banner rendered before", () => {
    const x: ReactNode = h(Alert, { tone: "error", children: "x" });
    expect(html(x)).toBe('<div class="mz-banner mz-banner--error" role="alert"><span>x</span></div>');
  });
});

describe("Button as a link (final fix wave)", () => {
  it("keeps its data-testid (e2e/hr.spec.ts clicks «employee-add», a link-button)", () => {
    const out = html(createElement(Button, { href: "/c1/hr/employees/new", "data-testid": "employee-add", children: "أضف موظفاً" } as Parameters<typeof Button>[0]));
    expect(out).toContain('data-testid="employee-add"');
    expect(out).toContain('href="/c1/hr/employees/new"');
  });
});
