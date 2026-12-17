import { createElement } from "react";
import type { ReactElement } from "react";
import { renderToStaticMarkup as html } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { Alert } from "../Alert";
import { ApprovalDialog } from "../ApprovalDialog";
import { runApproval } from "../approval";
import { Button } from "../Button";
import { comboAction } from "../combobox-model";
import { DataTable } from "../DataTable";
import { DateInput, DateRange, isRangeInvalid } from "../DateInput";
import { Dialog } from "../Dialog";
import { ConfirmDialog, FormDialog } from "../dialogs";
import { DownloadLink } from "../DownloadLink";
import { Form } from "../Form";
import { HiddenInput, CellCheckbox, Switch } from "../inputs";
import { ItemPicker } from "../ItemPicker";
import { LineItemsGrid } from "../LineItemsGrid";
import { QuantityInput } from "../QuantityInput";
import { Restricted, Warnings } from "../Restricted";
import { normalizeQuantity } from "@/lib/money/numerals";

const h = createElement as unknown as (type: unknown, props?: unknown, ...children: unknown[]) => ReactElement;

describe("Dialog dismissal (N-2, m-8)", () => {
  const base = { open: true, onClose: () => {}, title: "ت", closeLabel: "إلغاء" };
  it("by default the header button closes the dialog", () => {
    expect(html(h(Dialog, base, "x"))).not.toMatch(/<button[^>]*disabled/);
  });
  it("dismissible={false} disables the header button (Escape is blocked by onCancel)", () => {
    expect(html(h(Dialog, { ...base, dismissible: false }, "x"))).toMatch(/<button[^>]*disabled/);
  });
  it("FormDialog while pending: submit is busy, cancel is disabled, header close is disabled", () => {
    const out = html(h(FormDialog, { open: true, title: "ت", onClose: () => {}, onSubmit: () => {}, pending: true, submitLabel: "احفظ", cancelLabel: "إلغاء" }, "x"));
    expect(out).toContain('aria-busy="true"');
    expect((out.match(/<button[^>]*disabled/g) ?? []).length).toBeGreaterThanOrEqual(3);
  });
  it("ConfirmDialog while pending cannot be dismissed", () => {
    const out = html(h(ConfirmDialog, { open: true, title: "ت", onClose: () => {}, onConfirm: () => {}, confirmLabel: "نفّذ", cancelLabel: "إلغاء", pending: true }, "x"));
    expect((out.match(/<button[^>]*disabled/g) ?? []).length).toBeGreaterThanOrEqual(3);
  });
});

describe("dialog tones (colour and icon say what the dialog is about)", () => {
  const props = { open: true, title: "حذف الصنف", onClose: () => {}, onConfirm: () => {}, confirmLabel: "احذف", cancelLabel: "إلغاء" };
  it("a confirmation is a question by default: teal edge and a question icon, not an alert dialog", () => {
    const out = html(h(ConfirmDialog, props, "x"));
    expect(out).toContain("mz-dialog--confirm");
    expect(out).toContain("#mz-i-question");
    expect(out).toContain("mz-btn--primary");
  });
  it("warning: amber with the warning triangle", () => {
    const out = html(h(ConfirmDialog, { ...props, tone: "warning" }, "x"));
    expect(out).toContain("mz-dialog--warning");
    expect(out).toContain("#mz-i-alert");
  });
  it("danger: red with the stop sign, a destructive button, and its description read with the title", () => {
    const out = html(h(ConfirmDialog, { ...props, tone: "danger", description: "لا يمكن التراجع عن الحذف." }, "x"));
    expect(out).toContain("mz-dialog--danger");
    expect(out).toContain("#mz-i-octagon");
    expect(out).toContain("mz-btn--danger");
    const desc = out.match(/aria-describedby="([^"]+)"/)?.[1];
    expect(out).toContain(`id="${desc}" class="mz-dialog__desc">لا يمكن التراجع عن الحذف.`);
  });
  it("the icon is decorative: the title names the dialog", () => {
    const out = html(h(ConfirmDialog, { ...props, tone: "success" }, "x"));
    expect(out).toMatch(/class="mz-dialog__badge"><svg[^>]*aria-hidden="true"/);
  });
  it("a plain FormDialog has no tone; a FormDialog can take one", () => {
    const form = { open: true, title: "ت", onClose: () => {}, onSubmit: () => {}, submitLabel: "احفظ", cancelLabel: "إلغاء" };
    expect(html(h(FormDialog, form, "x"))).not.toContain("mz-dialog__badge");
    expect(html(h(FormDialog, { ...form, tone: "danger" }, "x"))).toContain("mz-btn--danger");
  });
});

describe("ConfirmDialog danger tone and required reason", () => {
  const props = { open: true, title: "عكس القيد", onClose: () => {}, onConfirm: () => {}, confirmLabel: "اعكس", cancelLabel: "إلغاء" };
  it("danger tone styles the confirm button as danger", () => {
    expect(html(h(ConfirmDialog, { ...props, tone: "danger" }, "x"))).toContain("mz-btn--danger");
    expect(html(h(ConfirmDialog, props, "x"))).not.toContain("mz-btn--danger");
  });
  it("a required reason is a labelled field and keeps the confirm button disabled while empty", () => {
    const reason = { label: "سبب العكس", value: "", onChange: () => {}, required: true };
    const out = html(h(ConfirmDialog, { ...props, reason }, "x"));
    expect(out).toContain("سبب العكس");
    expect(out).toMatch(/<button[^>]*mz-btn--primary[^>]*disabled|<button[^>]*disabled[^>]*mz-btn--primary/);
  });
  it("with a reason typed the confirm button is enabled", () => {
    const reason = { label: "سبب العكس", value: "خطأ في المبلغ", onChange: () => {}, required: true };
    const out = html(h(ConfirmDialog, { ...props, tone: "danger", reason }, "x"));
    expect(out).not.toMatch(/<button[^>]*mz-btn--danger[^>]*disabled/);
  });
  it("whitespace is not a reason", () => {
    const reason = { label: "سبب", value: "   ", onChange: () => {}, required: true };
    expect(html(h(ConfirmDialog, { ...props, tone: "danger", reason }, "x"))).toMatch(/<button[^>]*mz-btn--danger[^>]*disabled/);
  });
  it("the reason error is announced", () => {
    const reason = { label: "سبب", value: "", onChange: () => {}, required: true, error: "السبب مطلوب" };
    expect(html(h(ConfirmDialog, { ...props, reason }, "x"))).toContain('role="alert"');
  });
});

describe("Alert success (m-10)", () => {
  it("looks different from info and is a polite status", () => {
    const out = html(h(Alert, { tone: "success", children: "حُفظ" }));
    expect(out).toContain("mz-banner--success");
    expect(out).toContain('role="status"');
    expect(html(h(Alert, { tone: "info", children: "x" }))).not.toContain("mz-banner--success");
  });
});

describe("DataTable: actions header never becomes a card label (m-5), footer row, row errors", () => {
  type R = { id: string; n: string; q: number };
  const rows: R[] = [{ id: "1", n: "سكر", q: 3 }, { id: "2", n: "أرز", q: 5 }];
  const columns = [
    { key: "n", header: "الصنف", kind: "name", cell: (r: R) => r.n },
    { key: "q", header: "الكمية", kind: "num", cell: (r: R) => String(r.q) },
    { key: "act", header: "احذف", kind: "actions", cell: () => "x" },
  ];
  it("the actions cell has no data-label", () => {
    const out = html(h(DataTable, { columns, rows, rowKey: (r: R) => r.id }));
    expect(out).not.toMatch(/mz-actions-cell"[^>]*data-label|data-label="احذف"/);
    expect(out).toContain('data-label="الكمية"');
  });
  it("a footer row renders the totals under their columns, with the first cell as the row title", () => {
    const out = html(h(DataTable, { columns, rows, rowKey: (r: R) => r.id, footer: { n: "الإجمالي", q: "8" } }));
    expect(out).toContain("<tfoot");
    expect(out).toMatch(/<tfoot class="mz-table__foot">.*الإجمالي.*8/);
  });
  it("a hidden column is also absent from the footer", () => {
    const cols = [...columns.slice(0, 1), { key: "q", header: "الكمية", kind: "num", hidden: true, cell: (r: R) => String(r.q) }];
    const out = html(h(DataTable, { columns: cols, rows, rowKey: (r: R) => r.id, footer: { n: "الإجمالي", q: "SECRET-TOTAL" } }));
    expect(out).not.toContain("SECRET-TOTAL");
  });
  it("a row error is shown under its row and announced", () => {
    const out = html(h(DataTable, { columns, rows, rowKey: (r: R) => r.id, rowError: (r: R) => (r.id === "2" ? "الكمية أكبر من المتاح" : undefined), errorSummary: (n: number) => `${n} أخطاء` }));
    expect(out).toContain("الكمية أكبر من المتاح");
    expect(out).toContain('role="alert"');
  });
});

describe("LineItemsGrid", () => {
  type L = { id: string; item: string; qty: string };
  const lines: L[] = [{ id: "a", item: "سكر", qty: "2" }, { id: "b", item: "أرز", qty: "1" }];
  const cols = [
    { key: "item", header: "الصنف", kind: "name", cell: (l: L) => l.item },
    { key: "qty", header: "الكمية", kind: "num", cell: (l: L) => l.qty },
  ];
  const base = { rows: lines, rowKey: (l: L) => l.id, columns: cols, onAdd: () => {}, onRemove: () => {}, addLabel: "أضف سطراً", removeLabel: (l: L) => `احذف ${l.item}`, totals: { item: "الإجمالي", qty: "3" }, removeHeader: "حذف", addedMessage: (n: number) => `أضيف ${n}`, removedMessage: (n: number) => `حذف ${n}`, errorSummary: (n: number) => `${n} أخطاء` };
  it("renders the lines, an accessible remove button per line, the add button and the totals row", () => {
    const out = html(h(LineItemsGrid, base));
    expect(out).toContain("احذف سكر");
    expect(out).toContain("احذف أرز");
    expect(out).toContain("أضف سطراً");
    expect(out).toMatch(/<tfoot class="mz-table__foot">.*الإجمالي.*3/);
  });
  it("shows a per-line error under that line", () => {
    const out = html(h(LineItemsGrid, { ...base, rowErrors: (l: L) => (l.id === "b" ? "الصنف مطلوب" : undefined) }));
    expect(out).toContain("الصنف مطلوب");
  });
  it("the add button is disabled at maxRows and when disabled", () => {
    expect(html(h(LineItemsGrid, { ...base, maxRows: 2 }))).toMatch(/<button[^>]*disabled[^>]*>أضف سطراً/);
    expect(html(h(LineItemsGrid, { ...base, disabled: true }))).toMatch(/<button[^>]*disabled[^>]*>أضف سطراً/);
  });
  it("an empty grid shows the empty sentence and still offers add", () => {
    const out = html(h(LineItemsGrid, { ...base, rows: [], emptyLabel: "لا أسطر بعد" }));
    expect(out).toContain("لا أسطر بعد");
    expect(out).toContain("أضف سطراً");
  });
});

describe("ItemPicker (combobox)", () => {
  const base = { label: "الصنف", query: "سك", onQueryChange: () => {}, onPick: () => {}, loadingLabel: "جارٍ البحث…", emptyLabel: "لا نتائج", countLabel: (n: number) => `${n} نتائج`,
    options: [{ id: "1", primary: "سكر الأمل", secondary: "SUG1" }, { id: "2", primary: "سكر ناعم", secondary: "SUG2", meta: "حبة" }] };
  it("is an ARIA combobox bound to a listbox", () => {
    const out = html(h(ItemPicker, { ...base, open: true }));
    expect(out).toContain('role="combobox"');
    expect(out).toContain('aria-autocomplete="list"');
    expect(out).toContain('aria-expanded="true"');
    expect(out).toContain('role="listbox"');
    expect(out.match(/role="option"/g)).toHaveLength(2);
    const controls = out.match(/aria-controls="([^"]+)"/)?.[1];
    expect(out).toContain(`id="${controls}"`);
  });
  it("closed: no listbox and aria-expanded false", () => {
    const out = html(h(ItemPicker, { ...base, open: false }));
    expect(out).toContain('aria-expanded="false"');
    expect(out).not.toContain('role="listbox"');
  });
  it("loading and empty states are announced politely", () => {
    expect(html(h(ItemPicker, { ...base, options: [], loading: true, open: true }))).toContain("جارٍ البحث…");
    expect(html(h(ItemPicker, { ...base, options: [], open: true }))).toContain("لا نتائج");
  });
  it("emptyBelow: the page says «no match» itself, so the picker draws no line that vanishes on blur (it still announces it)", () => {
    const out = html(h(ItemPicker, { ...base, options: [], open: true, emptyBelow: true }));
    expect(out).not.toContain("mz-combo__status");
    expect(out).toMatch(/role="status" aria-live="polite">لا نتائج</);
    expect(html(h(ItemPicker, { ...base, options: [], loading: true, open: true, emptyBelow: true }))).toContain("mz-combo__status");
  });
  it("the input is left-to-right friendly (scanner codes) and has its label", () => {
    const out = html(h(ItemPicker, { ...base, open: false }));
    expect(out).toMatch(/<label[^>]*>الصنف<\/label>/);
    expect(out).toContain('dir="auto"');
  });
});

describe("combobox keyboard model (scanner Enter safe)", () => {
  const st = (o: Partial<{ open: boolean; active: number; count: number; query: string }>) => ({ open: true, active: -1, count: 3, query: "x", ...o });
  it("ArrowDown opens and moves down, wrapping", () => {
    expect(comboAction("ArrowDown", st({ open: false }))).toEqual({ type: "open", index: 0, prevent: true });
    expect(comboAction("ArrowDown", st({ active: 0 }))).toEqual({ type: "move", index: 1, prevent: true });
    expect(comboAction("ArrowDown", st({ active: 2 }))).toEqual({ type: "move", index: 0, prevent: true });
  });
  it("ArrowUp moves up, wrapping", () => {
    expect(comboAction("ArrowUp", st({ active: 0 }))).toEqual({ type: "move", index: 2, prevent: true });
    expect(comboAction("ArrowUp", st({ active: -1 }))).toEqual({ type: "move", index: 2, prevent: true });
  });
  it("Enter on a highlighted option picks it", () => {
    expect(comboAction("Enter", st({ active: 1 }))).toEqual({ type: "pick", index: 1, prevent: true });
  });
  it("Enter with nothing highlighted submits the typed text (a scanner types the code and presses Enter) and never submits the form", () => {
    expect(comboAction("Enter", st({ active: -1, query: " 6221111111117 " }))).toEqual({ type: "submit-query", prevent: true });
    expect(comboAction("Enter", st({ open: false, query: "6221111111117" }))).toEqual({ type: "submit-query", prevent: true });
  });
  it("Enter on an empty box does nothing but still does not submit the form", () => {
    expect(comboAction("Enter", st({ query: "  ", active: -1 }))).toEqual({ type: "none", prevent: true });
  });
  it("Escape closes; other keys are left alone", () => {
    expect(comboAction("Escape", st({}))).toEqual({ type: "close", prevent: true });
    expect(comboAction("a", st({}))).toEqual({ type: "none", prevent: false });
  });
  it("with no options an arrow key does nothing", () => {
    expect(comboAction("ArrowDown", st({ count: 0 }))).toEqual({ type: "none", prevent: true });
  });
});

const QM = { comma: "اكتب الرقم بلا فاصلة", format: "اكتب رقماً فقط", grouping: "فاصل الآلاف", whole: "عدد صحيح", decimals: (n: number) => `حد ${n}` };

describe("QuantityInput", () => {
  it("normalizeQuantity turns Arabic-Indic digits and the Arabic decimal point into Latin and drops nothing", () => {
    expect(normalizeQuantity("٣٫٥")).toBe("3.5");
    expect(normalizeQuantity("۱۲")).toBe("12");
    expect(normalizeQuantity("1,5")).toBe("1,5"); // R41: a comma is kept so it can be refused, never read as a point
    expect(normalizeQuantity("1.2.3")).toBe("1.2.3"); // R41a: kept, so the field refuses it instead of reshaping it
    expect(normalizeQuantity("abc7")).toBe("abc7");
    expect(normalizeQuantity("")).toBe("");
  });
  it("refuses an ASCII comma with an Arabic field error that says how to write the number (R41)", () => {
    const out = html(h(QuantityInput, { label: "الكمية", value: "1,500", onChange: () => {}, messages: QM }));
    expect(out).toContain('aria-invalid="true"');
    expect(out).toContain("بلا فاصلة");
    expect(html(h(QuantityInput, { label: "الكمية", value: "1500", onChange: () => {}, messages: QM }))).not.toContain("aria-invalid");
  });
  it("rejects more decimals than the unit allows, per unit (0 for pieces, 3 for kg)", () => {
    expect(html(h(QuantityInput, { label: "الكمية", value: "2.5", decimals: 0, onChange: () => {}, messages: QM }))).toContain("aria-invalid=\"true\"");
    expect(html(h(QuantityInput, { label: "الكمية", value: "2.5", decimals: 3, onChange: () => {}, messages: QM }))).not.toContain("aria-invalid");
    expect(html(h(QuantityInput, { label: "الكمية", value: "2.5555", decimals: 3, onChange: () => {}, messages: QM }))).toContain("aria-invalid=\"true\"");
  });
  it("an explicit error from the server wins over the typed-text problem", () => {
    expect(html(h(QuantityInput, { label: "الكمية", value: "1,5", error: "خطأ الخادم", onChange: () => {}, messages: QM }))).toContain("خطأ الخادم");
  });
  it("renders the number ltr with the decimal keypad and a unit name beside it", () => {
    const out = html(h(QuantityInput, { label: "الكمية", value: "2", onChange: () => {}, messages: QM, unit: "كرتونة" }));
    expect(out).toContain('inputMode="decimal"');
    expect(out).toContain('dir="ltr"');
    expect(out).toContain("كرتونة");
    expect(out).toMatch(/<label[^>]*>الكمية<\/label>/);
  });
  it("with several units it renders a labelled unit select", () => {
    const out = html(h(QuantityInput, { label: "الكمية", value: "2", onChange: () => {}, messages: QM, units: [{ value: "p", label: "حبة" }, { value: "c", label: "كرتونة" }], unitValue: "c", onUnitChange: () => {}, unitLabel: "الوحدة" }));
    expect(out).toContain("<select");
    expect(out).toContain("الوحدة");
  });
  it("shows its error as an alert", () => {
    expect(html(h(QuantityInput, { label: "الكمية", value: "", onChange: () => {}, messages: QM, error: "أكبر من الصفر" }))).toContain('role="alert"');
  });
});

const DM = { placeholder: "يوم/شهر/سنة", format: "f", notReal: "n", required: "r", pick: "p", before: (d: string) => d, after: (d: string) => d };

describe("DateInput and DateRange", () => {
  it("DateInput is a labelled field, left-to-right, showing day/month/year", () => {
    const out = html(h(DateInput, { label: "التاريخ", value: "2026-12-03", onChange: () => {}, messages: DM }));
    expect(out).toContain('value="03/12/2026"');
    expect(out).toContain('dir="ltr"');
  });
  it("isRangeInvalid: from after to is invalid; empty or equal is fine", () => {
    expect(isRangeInvalid("2026-12-05", "2026-12-01")).toBe(true);
    expect(isRangeInvalid("2026-12-01", "2026-12-01")).toBe(false);
    expect(isRangeInvalid("", "2026-12-01")).toBe(false);
  });
  it("DateRange shows two fields and the invalid-range message under the end date", () => {
    const out = html(h(DateRange, { from: "2026-12-05", to: "2026-12-01", onChange: () => {}, fromLabel: "من", toLabel: "إلى", invalidMessage: "تاريخ البداية بعد النهاية", messages: DM }));
    expect(out.match(/placeholder=/g)).toHaveLength(2);
    expect(out).toContain("تاريخ البداية بعد النهاية");
    expect(out).toContain('aria-invalid="true"');
  });
  it("a valid range shows no message", () => {
    const out = html(h(DateRange, { from: "2026-12-01", to: "2026-12-05", onChange: () => {}, fromLabel: "من", toLabel: "إلى", invalidMessage: "تاريخ البداية بعد النهاية", messages: DM }));
    expect(out).not.toContain("تاريخ البداية بعد النهاية");
  });
});

describe("Switch, CellCheckbox, HiddenInput, Form action", () => {
  it("Switch is a checkbox with role=switch and its label", () => {
    const out = html(h(Switch, { label: "السماح بالمخزون السالب", checked: true, onChange: () => {} }));
    expect(out).toContain('role="switch"');
    expect(out).toContain("السماح بالمخزون السالب");
    expect(out).toContain("checked");
  });
  it("CellCheckbox always carries an accessible name", () => {
    const out = html(h(CellCheckbox, { label: "المبيعات — عرض", checked: false, onChange: () => {} }));
    expect(out).toContain('aria-label="المبيعات — عرض"');
    expect(out).toContain('type="checkbox"');
  });
  it("HiddenInput renders a hidden field", () => {
    expect(html(h(HiddenInput, { name: "id", value: "7" }))).toBe('<input type="hidden" name="id" value="7"/>');
  });
  it("Form accepts a server action", () => {
    const out = html(h(Form, { action: "/x" }, "y"));
    expect(out).toContain('action="/x"');
    expect(out).toContain("noValidate");
  });
});

describe("DownloadLink", () => {
  it("is a plain anchor with the download attribute (never prefetched like a page)", () => {
    const out = html(h(DownloadLink, { href: "/api/x.csv", filename: "x.csv", children: "نزّل" }));
    expect(out).toMatch(/^<a /);
    expect(out).toContain('download="x.csv"');
    expect(out).toContain('href="/api/x.csv"');
  });
  it("can look like a button", () => {
    expect(html(h(DownloadLink, { href: "/a", variant: "button", children: "نزّل" }))).toContain("mz-btn");
    expect(html(h(DownloadLink, { href: "/a", children: "نزّل" }))).toContain("mz-link");
  });
});

describe("Restricted and Warnings", () => {
  it("Restricted explains what is hidden and why, without any data", () => {
    const out = html(h(Restricted, { title: "التكلفة مخفية" }, "لا تملك صلاحية عرض التكلفة"));
    expect(out).toContain("التكلفة مخفية");
    expect(out).toContain("لا تملك صلاحية عرض التكلفة");
  });
  it("Warnings: a list shows one warning alert each", () => {
    const out = html(h(Warnings, { warnings: [{ code: "RATE_STALE", message: "سعر الدولار قديم" }, { code: "X", message: "تنبيه آخر" }], unavailable: "التنبيهات غير متاحة" }));
    expect(out).toContain("سعر الدولار قديم");
    expect(out).toContain("تنبيه آخر");
    expect(out).toContain("mz-banner--warn");
  });
  it("Warnings: null (a replayed request) says the warnings are not available instead of showing none", () => {
    const out = html(h(Warnings, { warnings: null, unavailable: "التنبيهات غير متاحة" }));
    expect(out).toContain("التنبيهات غير متاحة");
  });
  it("Warnings: an empty list or undefined shows nothing", () => {
    expect(html(h(Warnings, { warnings: [], unavailable: "u" }))).toBe("");
    expect(html(h(Warnings, { unavailable: "u" }))).toBe("");
  });
});

describe("ApprovalDialog PIN hygiene (m-9)", () => {
  const props = { open: true, title: "موافقة", pinLabel: "الرمز", submitLabel: "وافق", cancelLabel: "إلغاء", onApprove: () => {}, onClose: () => {} };
  it("tells password managers not to save or fill the PIN", () => {
    const out = html(h(ApprovalDialog, props));
    for (const a of ['data-1p-ignore', 'data-lpignore="true"', 'data-bwignore', 'data-form-type="other"', 'autoComplete="off"']) expect(out, a).toContain(a);
  });
  it("runApproval clears the PIN when onApprove succeeds", async () => {
    let cleared = 0;
    await runApproval("1234", async () => {}, () => { cleared++; });
    expect(cleared).toBe(1);
  });
  it("runApproval clears the PIN when onApprove throws or rejects, and does not leak the error", async () => {
    let cleared = 0;
    const clear = () => { cleared++; };
    expect(await runApproval("1234", async () => { throw new Error("net"); }, clear)).toBe(false);
    expect(await runApproval("1234", () => { throw new Error("sync"); }, clear)).toBe(false);
    expect(cleared).toBe(2);
  });
  it("runApproval passes the PIN to onApprove", async () => {
    let got = "";
    await runApproval("9876", (p) => { got = p; }, () => {});
    expect(got).toBe("9876");
  });
});

describe("Button pending keeps working with the dialogs", () => {
  it("is unchanged", () => {
    expect(html(h(Button, { variant: "primary", children: "x" }))).toBe('<button type="button" class="mz-btn mz-btn--primary">x</button>');
  });
});
