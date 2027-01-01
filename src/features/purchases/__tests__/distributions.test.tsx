import { NextIntlClientProvider, createTranslator } from "next-intl";
import { useState } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { errorMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { fail, ok } from "@/lib/actions/result";
import { driveForm as drive } from "@/lib/__tests__/form-driver";
import type { DistributionRow, OpenExpense, ShareLine } from "@/types/distributions";

const act = vi.hoisted(() => ({ send: vi.fn(), form: vi.fn(), success: vi.fn(), warning: vi.fn() }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("../actions", () => ({ postDistributionAction: act.send, cancelDistributionAction: act.send, distributionFormAction: act.form, findExpensesAction: act.form, setImportAction: act.send }));
vi.mock("@/lib/hooks/useNotify", () => ({ useNotify: () => ({ success: act.success, warning: act.warning }), ofThisPage: (id: string, label: string) => ({ id, label }), byName: (label: string) => ({ id: label, label }) }));
vi.mock("next-intl", async (real) => {
  const lib = await real<typeof import("next-intl")>();
  const on = () => (globalThis as { driven?: boolean }).driven;
  return { ...lib, useLocale: () => (on() ? "ar" : lib.useLocale()), useTranslations: (namespace: string) => (on() ? lib.createTranslator({ locale: "ar", messages: ar, namespace: namespace as never }) : lib.useTranslations(namespace as never)) };
});
vi.mock("@/lib/supabase/server", () => ({ createServerClient: vi.fn() }));
const { distributionPayload } = await import("../service");
const { distributionSchema } = await import("../schemas");
const { distributionErrorsOf } = await import("../components/distribution-errors");
const { purchaseErrorsOf } = await import("../components/purchase-errors");
const { useClaimRequests, MaybeRecorded } = await import("../components/KeptRequests");
const dialogs = await import("../components/DistributeDialog");
const tab = new Map<string, string>();
vi.stubGlobal("window", { location: { search: "", pathname: "/c" }, sessionStorage: { getItem: (k: string) => tab.get(k) ?? null, setItem: (k: string, v: string) => { tab.set(k, v); }, removeItem: (k: string) => { tab.delete(k); } } });
vi.stubGlobal("document", { querySelector: () => null, querySelectorAll: () => [] });

const U = (n: number) => `aaaaaaaa-0000-4000-8000-00000000000${n}`;
const langs = [["ar", ar], ["en", en]] as const;
const of = (l: "ar" | "en", namespace: string) => createTranslator({ locale: l, messages: (l === "ar" ? ar : en) as typeof ar, namespace: namespace as never }) as unknown as ErrorsTranslator;

// the page holds the window's requests; the driver runs one component, so the two are one here. The window is fetched at a press: after the page has looked in the tab
const held = <P extends { requests: ReturnType<typeof useClaimRequests>; fresh?: ReturnType<typeof useClaimRequests> }>(Dialog: (p: P) => React.ReactElement, what: "expense" | "expenseEdit" | "expenseCancel", id: string | null) => function Held(p: Omit<P, "requests" | "fresh">) {
  const requests = useClaimRequests({ companyId: "c", invoiceId: "inv", claimId: id, what, userId: "me" });
  const fresh = useClaimRequests({ companyId: "c", invoiceId: "inv", claimId: id, what: "expenseNew", userId: "me" });
  const [drawn, setDrawn] = useState(false);
  if (!drawn) { setDrawn(true); return <></>; }
  return Dialog({ ...p, requests, fresh } as unknown as P);
};
const at = { companyId: "c", userId: "me", invoiceId: "inv", known: {}, branchId: "b", may: { pay: true, rate: true } };
const line = (id: string, over: Partial<ShareLine> = {}): ShareLine => ({ id, itemName: `صنف ${id}`, unitName: "حبة", factor: "1", qty: "10", ordered: "10", u: "10", net: "1000", weight: null, before: "1000.00", ...over });
const exp = (id: string, over: Partial<OpenExpense> = {}): OpenExpense => ({ journalLineId: id, entryId: "e", number: `JV-${id}`, date: "2026-12-20", sourceType: "manual", sourceId: "e", code: "5121", nameAr: "جمارك", nameEn: null, basis: "value", branch: "م", description: null, currency: "SDG", amountCurrency: 100, amount: 100, distributed: 0, remaining: 100, available: 100, tax: 0, ...over });
const opens = (lines: ShareLine[], rows: OpenExpense[]) => ok({ lines, expenses: { rows, count: rows.length, found: rows.length, remaining: 0, other: 0, net: 0, dateFrom: null, dateTo: "2026-12-31", allBranches: true } });
const row: DistributionRow = { id: "d1", number: "EXD-1", status: "posted", date: "2026-12-21", amount: 60, transit: 0, inventory: 60, cogs: 0, loss: 0, notes: null, invoiceId: "inv", invoiceNumber: "PUR-1", createdAt: "", createdBy: null, cancelDate: null, cancelReason: null, cancelledBy: null, replaces: null, replacedBy: null, requests: [],
  sources: [{ lineNo: 1, amount: 60, shares: [{ invoiceLineId: "a", amount: 60 }], hidden: false, journalLineId: "x", entryId: "e", number: "JV-x", date: "2026-12-20", sourceType: "manual", sourceId: "e", code: "5121", nameAr: "جمارك", nameEn: null, description: null, basis: "value", debit: 100, tax: 17, remaining: 40 }] };
const nothing = () => {};
const common = { at, open: true, onClose: nothing, onAfresh: nothing, onDone: nothing };
const settle = () => new Promise((r) => setTimeout(r));
const driveForm = (e: React.ReactElement) => { const f = drive(e, { effects: true, memo: true }); f.elements(); return f; };
type Driven = ReturnType<typeof driveForm>;
/** every sentence on it */
const said = (f: Driven) => f.elements().flatMap((e) => [e.props.error, ...[e.props.children].flat()]).filter((x) => typeof x === "string").join(" | ");
const pick = async (f: Driven, id: string) => { (f.elements().find((e) => "options" in e.props && "messages" in e.props)!.props.onChange as (v: string) => void)(id); await settle(); };
const tables = (f: Driven) => f.elements().filter((e) => "rows" in e.props && "columns" in e.props).map((e) => e.props as unknown as { rows: unknown[]; columns: { key: string; cell: (r: unknown) => React.ReactNode }[]; rowError?: (r: unknown) => string | undefined });
const cell = (f: Driven, table: number, r: number, key: string) => { const t = tables(f)[table]; return renderToStaticMarkup(<NextIntlClientProvider locale="ar" messages={ar} timeZone="UTC">{t.columns.find((c) => c.key === key)!.cell(t.rows[r])}</NextIntlClientProvider>).replace(/<[^>]+>/g, ""); };
const input = (f: Driven, table: number, r: number, key: string) => { const t = tables(f)[table]; const find = (x: unknown): { onChange: (e: unknown) => void } | null => { const el = x as { props?: { onChange?: unknown; children?: unknown } } | null; if (!el?.props) return null; if (el.props.onChange) return el.props as never; for (const c of [el.props.children].flat()) { const y = find(c); if (y) return y; } return null; }; return find(t.columns.find((c) => c.key === key)!.cell(t.rows[r]))!; };
const type = (f: Driven, table: number, r: number, key: string, v: string) => input(f, table, r, key).onChange({ target: { value: v } });
beforeEach(() => { tab.clear(); vi.clearAllMocks(); });

const Distribute = held(dialogs.DistributeDialog, "expense", null), Edit = held(dialogs.DistributeDialog, "expenseEdit", "d1"), Undo = held(dialogs.CancelDistributionDialog, "expenseCancel", "d1");

describe("the payload", () => {
  it("says only what was given; amounts as numbers; an edit sends no date", () => {
    const base = { companyId: U(1), requestId: U(2), invoiceId: U(3), sources: [{ journalLineId: U(4), amount: "١٢٫٥", basis: "manual", shares: [{ invoiceLineId: U(5), amount: "12.50" }] }] };
    const parsed = distributionSchema.omit({ companyId: true }).parse(base);
    expect(distributionPayload(parsed)).toEqual({ request_id: U(2), invoice_id: U(3), sources: [{ journal_line_id: U(4), amount_base: 12.5, basis: "manual", shares: [{ invoice_line_id: U(5), amount: 12.5 }] }] });
    expect(distributionPayload({ ...parsed, weights: [{ invoiceLineId: U(5), weightKg: "3.5" }], replaces: { distributionId: U(6), reason: "x" } })).toMatchObject({ weights: [{ invoice_line_id: U(5), weight_kg: 3.5 }], replaces: { distribution_id: U(6), reason: "x" } });
    expect(distributionSchema.safeParse({ ...base, sources: [] }).success).toBe(false);
    expect(distributionSchema.safeParse({ ...base, sources: [{ ...base.sources[0], amount: "1.001" }] }).success).toBe(false);
  });
});

describe("the window", () => {
  beforeEach(() => { (globalThis as { driven?: boolean }).driven = true; return () => { (globalThis as { driven?: boolean }).driven = false; }; });
  it("shares while typing as the server will, and sends what is on it", async () => {
    act.form.mockResolvedValue(opens([line("a"), line("b", { net: "500", before: "500.00" })], [exp("x")]));
    const f = driveForm(<Distribute {...common} />);
    await settle();
    await pick(f, "x");
    expect([cell(f, 1, 0, "share"), cell(f, 1, 1, "share"), cell(f, 1, 0, "after")]).toEqual(["66.67 ج.س", "33.33 ج.س", "1,066.67 ج.س"]);
    type(f, 0, 0, "typed", "30");
    expect(cell(f, 1, 0, "share")).toBe("20 ج.س");
    act.send.mockResolvedValue(ok({ number: "EXD-9", status: "posted", transit: 0, inventory: 30, cogs: 0, loss: 0 }));
    await f.submit();
    expect(act.send).toHaveBeenCalledTimes(1);
    expect(act.send.mock.calls[0][0]).toMatchObject({ companyId: "c", invoiceId: "inv", sources: [{ journalLineId: "x", amount: "30", basis: "value" }] });
    expect(act.send.mock.calls[0][0]).not.toHaveProperty("replaces");
    expect(act.success.mock.calls[0][0]).toBe("سُجّل التوزيع EXD-9. في الطريق 0 ج.س، في المخزون 30 ج.س، على تكلفة المبيعات 0 ج.س.");
  });
  it("starts at what its account holds when a credit took a part, and says so", async () => {
    act.form.mockResolvedValue(opens([line("a")], [exp("x", { available: 70, tax: 17 })]));
    const f = driveForm(<Distribute {...common} />);
    await settle(); await pick(f, "x");
    expect(cell(f, 0, 0, "kind")).toContain("المتاح منه 70 ج.س");
    expect(cell(f, 0, 0, "kind")).toContain("والضريبة 17 ج.س على حساب الضريبة، ولا تُوزَّع");
    expect(cell(f, 1, 0, "share")).toBe("70 ج.س");
  });
  it("does not send what it knows is wrong: nothing chosen, shares that do not meet, a weight missing", async () => {
    act.form.mockResolvedValue(opens([line("a"), line("b")], [exp("x")]));
    const f = driveForm(<Distribute {...common} />);
    await settle();
    await f.submit();
    expect(said(f)).toContain("أضف مصروفًا واحدًا على الأقل.");
    await pick(f, "x");
    input(f, 0, 0, "basis").onChange({ target: { value: "manual" } });
    type(f, 1, 0, "m-x", "60"); type(f, 1, 1, "m-x", "30");
    await f.submit();
    expect(tables(f)[0].rowError!(tables(f)[0].rows[0])).toBe("مجموع الأنصبة 90 ج.س والمصروف 100 ج.س: يجب أن يتساويا.");
    input(f, 0, 0, "basis").onChange({ target: { value: "weight" } });
    await f.submit();
    expect(said(f)).toContain("اكتب وزن «صنف a» لتوزّع بالوزن.");
    expect(act.send).not.toHaveBeenCalled();
    type(f, 1, 0, "weight", "3"); type(f, 1, 1, "weight", "1");
    act.send.mockResolvedValue(ok({ number: "EXD-9", status: "posted", transit: 0, inventory: 100, cogs: 0, loss: 0 }));
    await f.submit();
    expect(act.send.mock.calls[0][0]).toMatchObject({ sources: [{ basis: "weight" }], weights: [{ invoiceLineId: "a", weightKg: "3" }, { invoiceLineId: "b", weightKg: "1" }] });
  });
  it("an edit gives its own part back, asks why, and sends no date", async () => {
    act.form.mockResolvedValue(opens([line("a")], [exp("x", { remaining: 40, available: 40 })]));
    const f = driveForm(<Edit {...common} row={row} />);
    await settle();
    expect(cell(f, 0, 0, "kind")).toContain("والضريبة 17 ج.س على حساب الضريبة، ولا تُوزَّع");
    expect(act.form.mock.calls[0][0]).toMatchObject({ replacing: "d1" });
    expect(cell(f, 0, 0, "left")).toBe("100 ج.س");
    await f.submit();
    expect(act.send).not.toHaveBeenCalled();
    f.change(ar.purchases.distributions.editReason, "سبب");
    act.send.mockResolvedValue(ok({ number: "EXD-2", status: "posted", transit: 0, inventory: 60, cogs: 0, loss: 0 }));
    await f.submit();
    expect(act.send.mock.calls[0][0]).toMatchObject({ sources: [{ journalLineId: "x", amount: "60.00" }], replaces: { distributionId: "d1", reason: "سبب" } });
    expect(act.send.mock.calls[0][0]).not.toHaveProperty("date");
  });
  it.each([["a distribution", () => <Distribute {...common} />, async (f: Driven) => { await settle(); await pick(f, "x"); }], ["an edit", () => <Edit {...common} row={row} />, async (f: Driven) => { await settle(); f.change(ar.purchases.distributions.editReason, "سبب"); }]])("%s whose answer is lost, the page reloaded, the same press: the SAME request", async (_n, form, fill) => {
    act.form.mockResolvedValue(opens([line("a")], [exp("x")]));
    const f = driveForm(form());
    await fill(f);
    act.send.mockRejectedValueOnce(new Error("network"));
    await f.submit();
    expect(said(f)).toContain(ar.purchases.distributions.lost);
    const sent = act.send.mock.calls[0][0];
    act.form.mockClear();
    const again = driveForm(form());
    await settle();
    expect(said(again)).toContain(ar.purchases.distributions.lost);
    expect(act.form).not.toHaveBeenCalled();
    act.send.mockResolvedValue(ok({ number: "EXD-9", status: "posted", transit: 0, inventory: 100, cogs: 0, loss: 0, replayed: true }));
    await again.submit();
    expect(act.send.mock.calls[1][0]).toEqual(sent);
    expect(tab.size).toBe(0);
  });
  it("a cancel whose answer is lost: the same", async () => {
    const confirm = async (f: Driven) => { await (f.elements().find((e) => "onConfirm" in e.props)!.props.onConfirm as () => unknown)(); await settle(); };
    const f = driveForm(<Undo {...common} row={row} />);
    await settle();
    (f.elements().find((e) => "onConfirm" in e.props)!.props.reason as { onChange: (v: string) => void }).onChange("خطأ");
    act.send.mockResolvedValueOnce(fail("UNKNOWN"));
    await confirm(f);
    const again = driveForm(<Undo {...common} row={row} />);
    await settle();
    act.send.mockResolvedValue(ok({ number: "EXD-1", status: "cancelled" }));
    await confirm(again);
    expect(act.send.mock.calls[1][0]).toEqual(act.send.mock.calls[0][0]);
    expect(act.send.mock.calls[0][0]).toMatchObject({ distributionId: "d1", reason: "خطأ" });
  });
  it("the page itself warns while the window is closed, and says when it was recorded", () => {
    (globalThis as { driven?: boolean }).driven = false;
    const draw = (recorded: string | null) => renderToStaticMarkup(<NextIntlClientProvider locale="ar" messages={ar} timeZone="UTC"><MaybeRecorded distribution shown open={false} onForget={nothing} requests={{ lost: true, recorded } as never} /></NextIntlClientProvider>);
    expect(draw(null)).toContain("ربما سُجّل التوزيع");
    expect(draw("EXD-4")).toContain("(التوزيع EXD-4)");
  });
});

// every refusal of the three RPCs, as the server words it, with the figures it carries
const REFUSALS: [string, object][] = [
  ...(["not_import_account", "not_posted", "not_found", "duplicate", "branch_inactive", "no_basis", "share_line", "invalid", "invalid_amount"].map((code) => ["sources", { code, line: 1 }] as [string, object])),
  ["sources", { code: "exceeds_remaining", line: 1, remaining: 1852.25 }], ["sources", { code: "exceeds_balance", line: 1, account: "5121", balance: 0 }], ["sources", { code: "sum_mismatch", line: 1, sum: 80, amount: 90 }],
  ["weights", { code: "weight_required", item: "سكر" }], ["weights", { code: "invalid" }], ["invoice_id", { code: "branch_inactive" }], ["invoice_id", { code: "immediate" }], ["invoice_id", { code: "not_posted", status: "draft" }], ["receipt_note_id", { code: "not_found" }],
  ["distribution_date", { code: "future" }], ["distribution_date", { code: "edit_today" }], ["distribution_date", { code: "before_invoice", invoice_date: "2026-12-05" }], ["distribution_date", { code: "before_expense", date: "2026-12-05", number: "JV-1" }],
  ["distribution_date", { code: "before_cancel", date: "2026-12-05", number: "JV-1" }], ["distribution_date", { code: "before_receipt", note_date: "2026-12-05", number: "GRN-1" }], ["distribution_date", { code: "before_cost_change", date: "2026-12-05" }],
  ["distribution_date", { code: "period_closed", first_open: "2027-01-01" }], ["distribution_date", { code: "period_closed", first_open: null }], ["distribution_date", { code: "invalid" }], ["reason", { code: "required" }], ["reason", { code: "too_long" }], ["notes", { code: "too_long" }],
];
describe.each(langs)("the refusals (%s)", (l) => {
  const t = of(l, "purchases.distributions.errors"), te = of(l, "errors");
  it("each has a sentence of its own, whole, with its figures", () => {
    const said = REFUSALS.map(([field, e]) => {
      const r = distributionErrorsOf(t, te, fail("VALIDATION_FAILED", { errors: [{ field, ...e }] }));
      const text = [r.form, r.date, r.reason, r.notes, ...Object.values(r.lines)].filter(Boolean).join("|");
      expect(text, `${field} ${JSON.stringify(e)}`).not.toMatch(/\{|null|undefined|errors\.|^$/);
      expect(text).not.toBe(te("VALIDATION_FAILED"));
      for (const v of Object.values(e)) if (typeof v === "string" && /^(JV|GRN|5121|سكر)/.test(v)) expect(text).toContain(v);
      return `${field}:${text}`;
    });
    expect(new Set(said).size).toBe(REFUSALS.length);
  });
  it("a cancel that cannot be: what to do first, or that it cannot be done", () => {
    const say = (d: object) => distributionErrorsOf(t, te, fail("IN_USE", d), () => "سكر").form;
    const texts = [{ reason: "has_claims", number: "CLM-1", settled: false }, { reason: "has_claims", number: "CLM-1", settled: true }, { reason: "has_claims", number: "CLM-1", settled: true, fixed: true }, { reason: "branch_inactive", branch_id: "b" }, { reason: "own_transit", item_id: "i" }].map(say);
    expect(new Set(texts).size).toBe(5);
    for (const x of texts.slice(0, 3)) expect(x).toContain("CLM-1");
    expect(distributionErrorsOf(t, te, fail("DOCUMENT_NOT_DRAFT", { status: "cancelled" })).form).toBe(t("changed"));
  });
  it("what is true of some and of all, and of any day", () => {
    const truck = distributionErrorsOf(t, te, fail("IN_USE", { reason: "own_transit", item_id: "i" }), () => "سكر").form!;
    expect(truck).toMatch(l === "ar" ? /^من «سكر» بضاعة في الطريق بين مخازننا/ : /^Some of “سكر” is on the way between our warehouses/);
    expect(truck).not.toMatch(/كل ما عندنا|All we have/);
    const low = distributionErrorsOf(t, te, fail("VALIDATION_FAILED", { errors: [{ field: "sources", code: "exceeds_balance", line: 1, account: "5121", balance: 60 }] })).lines[1];
    expect(low).toMatch(l === "ar" ? /^المتاح من الحساب 5121/ : /^Only 60.* of account 5121 is available/);
    expect(low).not.toMatch(/رصيد|اليوم:|to today/);
  });
  it("the first open day is offered", () => {
    expect(distributionErrorsOf(t, te, fail("VALIDATION_FAILED", { errors: [{ field: "distribution_date", code: "period_closed", first_open: "2027-01-01" }] })).firstOpen).toBe("2027-01-01");
  });
  it("the forms of others say what a distribution holds: the voucher and the journal, the purchase, the claim, the import", () => {
    expect(errorMessage(te, fail("VALIDATION_FAILED", { errors: [{ field: "lines", code: "distributed", numbers: ["EXD-1", "EXD-2"] }] }))).toContain("EXD-1, EXD-2");
    const tp = of(l, "purchases.errors");
    for (const e of [{ reason: "has_expenses", numbers: ["EXD-7"] }, { reason: "later_distribution", number: "EXD-7" }]) expect(purchaseErrorsOf(tp, te, fail("VALIDATION_FAILED", { errors: [{ field: "lines", code: "stale", ...e }] })).form).toContain("EXD-7");
    const said = ["import_no_tax", "import_is_later", "import_usd_only", "import_expenses_after"].map((reason) => purchaseErrorsOf(tp, te, fail("VALIDATION_FAILED", { errors: [{ field: "lines", code: "stale", reason }] })).form);
    expect(new Set(said).size).toBe(4);
  });
  // the app of before, in the minutes between the database and it: its own messages, without the keys this PR adds
  it("an old page says something true and never that it can be stopped instead", () => {
    const old = structuredClone(l === "ar" ? ar : en) as typeof ar;
    delete (old.errors.form.lines as Record<string, string>).distributed;
    for (const k of Object.keys(old.purchases.errors.lines)) if (/has_expenses|later_distribution|stale_import/.test(k)) delete (old.purchases.errors.lines as Record<string, string>)[k];
    const was = (namespace: string) => createTranslator({ locale: l, messages: old, namespace: namespace as never }) as unknown as ErrorsTranslator;
    const general = was("errors")("VALIDATION_FAILED");
    expect(errorMessage(was("errors"), fail("VALIDATION_FAILED", { errors: [{ field: "lines", code: "distributed", numbers: ["EXD-1"] }] }))).toBe(general);
    for (const reason of ["has_expenses", "later_distribution", "import_no_tax", "import_is_later", "import_usd_only", "import_expenses_after"]) {
      const text = purchaseErrorsOf(was("purchases.errors"), was("errors"), fail("VALIDATION_FAILED", { errors: [{ field: "lines", code: "stale", reason, numbers: ["EXD-1"], number: "EXD-1" }] })).form!;
      expect([general, was("purchases.errors")("lines.stale")]).toContain(text);
    }
    expect(errorMessage(was("errors"), fail("IN_USE", { reason: "system" }))).toBe(was("errors")("inUse.system"));
  });
});
