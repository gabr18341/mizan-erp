import { createTranslator } from "next-intl";
import { useState } from "react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { fail, ok } from "@/lib/actions/result";
import { driveForm as drive } from "@/lib/__tests__/form-driver";
import type { DistributionRow } from "@/types/distributions";
import type { NewExpenseForm } from "@/types/import-expense";

const act = vi.hoisted(() => ({ send: vi.fn(), form: vi.fn(), docs: vi.fn(), voucher: vi.fn(), bill: vi.fn(), cancel: vi.fn(), success: vi.fn(), warning: vi.fn(), warnings: vi.fn() }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("../actions", () => ({ postImportExpenseAction: act.send, newExpenseFormAction: act.form, expenseDocsAction: act.docs, cancelImportExpenseAction: act.bill, cancelDistributionAction: act.cancel, postDistributionAction: vi.fn(), distributionFormAction: vi.fn(), findExpensesAction: vi.fn() }));
vi.mock("@/features/accounting/actions", () => ({ cancelVoucherAction: act.voucher }));
vi.mock("@/features/sales/actions", () => ({ uploadPaymentAttachmentAction: vi.fn() }));
vi.mock("@/lib/hooks/useNotify", () => ({ useNotify: () => ({ success: act.success, warning: act.warning, warnings: act.warnings }), ofThisPage: (id: string, label: string) => ({ id, label }), byName: (label: string) => ({ id: label, label }) }));
vi.mock("next-intl", async (real) => {
  const lib = await real<typeof import("next-intl")>();
  return { ...lib, useLocale: () => "ar", useTranslations: (namespace: string) => lib.createTranslator({ locale: "ar", messages: ar, namespace: namespace as never }) };
});
vi.mock("@/lib/supabase/server", () => ({ createServerClient: vi.fn() }));
const { importExpensePayload, purchasesService } = await import("../service");
const { purchasesRepo } = await import("../repository");
const { importExpenseSchema } = await import("../schemas");
const { expenseBody, expenseSums, filledTax } = await import("../components/new-expense");
const { newExpenseErrorsOf } = await import("../components/new-expense-errors");
const { AUTO_DUE, oldestFirst } = await import("../purchase-model");
const { useClaimRequests } = await import("../components/KeptRequests");
const { NewExpenseDialog } = await import("../components/NewExpense");
const { CancelDistributionDialog, wholeDocs } = await import("../components/DistributeDialog");
const tab = new Map<string, string>();
vi.stubGlobal("window", { location: { search: "", pathname: "/c" }, sessionStorage: { getItem: (k: string) => tab.get(k) ?? null, setItem: (k: string, v: string) => { tab.set(k, v); }, removeItem: (k: string) => { tab.delete(k); } } });
vi.stubGlobal("document", { querySelector: () => null, querySelectorAll: () => [] });
beforeEach(() => { tab.clear(); vi.clearAllMocks(); });
const U = (n: number) => `aaaaaaaa-0000-4000-8000-00000000000${n}`;
const settle = () => new Promise((r) => setTimeout(r));

describe("the request", () => {
  const f = { accountId: U(1), pay: "supplier" as const, boxId: U(2), supplierId: U(3), amount: "٣٠٠", withTax: true, tax: null, rate: "", date: "", reference: " S-2 ", paperDate: "2026-12-20", due: AUTO_DUE, description: "", image: null };
  const at = { companyId: U(4), branchId: U(5), may: { pay: true, rate: true }, requestId: U(6), currency: "SDG" as const };
  const sent = (b: object) => { const rest = importExpenseSchema.omit({ companyId: true }).parse(b); return importExpensePayload(rest) as Record<string, unknown>; };
  it("a bill: its supplier and branch, its tax, its paper; the due date only when somebody chose it", () => {
    const body = sent(expenseBody({ ...at, f, tax: "51.00" }));
    expect(body).toMatchObject({ request_id: U(6), account_id: U(1), currency: "SDG", payee: { type: "supplier", supplier_id: U(3), branch_id: U(5) }, reference: "S-2", document_date: "2026-12-20" });
    expect(Number(body.amount)).toBe(300);
    expect(Number(body.tax_amount)).toBe(51);
    for (const k of ["due_date", "expense_date", "exchange_rate", "description", "attachment_path"]) expect(body).not.toHaveProperty(k);
  });
  it("paid from a box: nothing of a bill goes with it, though it was typed before the choice", () => {
    const body = sent(expenseBody({ ...at, f: { ...f, pay: "cash" }, tax: "51.00" }));
    expect(body.payee).toEqual({ type: "cash", cash_account_id: U(2) });
    for (const k of ["tax_amount", "reference", "document_date", "due_date"]) expect(body).not.toHaveProperty(k);
  });
  it("the tax is filled from the company's percent, to the cent", () => {
    expect(filledTax("300", "17")).toBe("51.00");
    expect(filledTax("33.33", "17")).toBe("5.67");
    expect([filledTax("300", null), filledTax("x", "17")]).toEqual(["", ""]);
    expect(expenseSums("0", "-1")).toMatchObject({ amount: null, tax: null });
  });
});

describe("the debts stand as the server orders them", () => {
  const d = (id: string, kind: "credit" | "invoice", number: string | null, due: string | null = "2026-12-20") => ({ kind, invoice_id: kind === "invoice" ? id : null, credit_id: kind === "credit" ? id : null, number, currency: "SDG" as const, doc_date: "2026-12-01", due_date: due, owed: 1, open: 1 });
  it("of one day: what is not an invoice first, by number, those without one last, then the id", () => {
    const list = [d("1", "invoice", "PUR-1"), d("2", "credit", null), d("9", "credit", "IEX-2"), d("8", "credit", "IEX-10"), d("0", "credit", "IEX-1", null)];
    expect(oldestFirst(list).map((x) => x.number ?? "—")).toEqual(["IEX-10", "IEX-2", "—", "PUR-1", "IEX-1"]);
  });
});

const REFUSALS: [string, object][] = [["account_id", { code: "not_import_account" }], ["currency", { code: "mismatch" }], ["amount", { code: "invalid" }], ...["invalid", "supplier_only", "not_for_customs", "exceeds_amount"].map((code) => ["tax_amount", { code }] as [string, object]),
  ["expense_date", { code: "future" }], ["expense_date", { code: "period_closed", first_open: "2027-01-01" }], ["expense_date", { code: "period_closed", first_open: null }], ...["future", "too_old", "supplier_only"].map((code) => ["document_date", { code, max: 3650 }] as [string, object]),
  ["due_date", { code: "before_bill_date", bill_date: "2026-12-05" }], ...["too_far", "invalid", "supplier_only"].map((code) => ["due_date", { code, max: 3650 }] as [string, object]), ["branch_id", { code: "inactive" }], ["cash_account_id", { code: "inactive" }], ["cash_account_id", { code: "not_found" }],
  ["supplier_id", { code: "inactive" }], ["supplier_id", { code: "not_found" }], ...["missing", "invalid", "not_allowed"].map((code) => ["exchange_rate", { code }] as [string, object]), ["reference", { code: "too_long" }], ["description", { code: "too_long" }], ["attachment_path", { code: "invalid" }],
  ["reason", { code: "required" }], ["reason", { code: "too_long" }], ["lines", { code: "distributed", numbers: ["EXD-1", "EXD-2"] }]];
describe.each([["ar", ar], ["en", en]] as const)("what is refused (%s)", (l, messages) => {
  const of = (namespace: string) => createTranslator({ locale: l, messages: messages as typeof ar, namespace: namespace as never }) as unknown as ErrorsTranslator;
  const say = (r: ReturnType<typeof fail>) => newExpenseErrorsOf(of("purchases.newExpense.errors"), of("errors"), r);
  it("each has a whole sentence, with its figures", () => {
    for (const [field, e] of REFUSALS) {
      const r = say(fail("VALIDATION_FAILED", { errors: [{ field, ...e }] })), text = [r.form, ...Object.values(r.fields)].filter(Boolean).join("|");
      expect(text, `${field} ${JSON.stringify(e)}`).not.toMatch(/\{|null|undefined|errors\.|^$/);
      expect(text).not.toBe(of("errors")("VALIDATION_FAILED"));
    }
    expect(say(fail("VALIDATION_FAILED", { errors: [{ field: "lines", code: "distributed", numbers: ["EXD-1", "EXD-2"] }] })).form).toContain("EXD-1, EXD-2");
    expect(say(fail("VALIDATION_FAILED", { errors: [{ field: "expense_date", code: "period_closed", first_open: "2027-01-01" }] })).firstOpen).toBe("2027-01-01");
  });
  it("a bill that was paid, and a day that is closed", () => {
    expect(say(fail("IN_USE", { reason: "has_settlements" })).form).toBe(messages.purchases.newExpense.errors.has_settlements);
    expect(say(fail("PERIOD_CLOSED", { date: "2027-01-01" })).form).toBe(messages.purchases.newExpense.errors.todayClosed);
  });
});

const lists: NewExpenseForm = { accounts: [{ id: "sea", code: "5123", nameAr: "نولون", nameEn: null, basis: "weight", customs: false }, { id: "cus", code: "5121", nameAr: "جمارك", nameEn: null, basis: "value", customs: true }], boxes: [{ id: "box", name: "الخزينة", currency: "SDG", branchId: "b" }],
  suppliers: [{ id: "s", name: "وكيل", currency: "SDG", termsDays: 10 }], taxPercent: "17", usdRate: null, today: "2027-01-01" };
const driveForm = (e: React.ReactElement) => { const f = drive(e, { effects: true, memo: true }); f.elements(); return f; };
type Driven = ReturnType<typeof driveForm>;
// the part that is asked about is the model of the dialog: its fields are a component of their own, called here with what the dialog gives it
const fields = (f: Driven) => { const e = f.elements().find((x) => "m" in x.props)!; return (e.props as { m: { patch: (p: object) => void; f: Record<string, unknown>; errors: { form: string | null; fields: Record<string, string> }; taxed: boolean; tax: string; lost: boolean } }).m; };
function Held(p: { done: (x: unknown) => void }) {
  const requests = useClaimRequests({ companyId: "c", invoiceId: "-", claimId: null, what: "expenseNew", userId: "me" });
  const [drawn, setDrawn] = useState(false);
  if (!drawn) { setDrawn(true); return <></>; }
  return NewExpenseDialog({ at: { companyId: "c", branchId: "b", may: { pay: true, rate: true } }, requests, open: true, onClose: () => {}, onAfresh: () => {}, onDone: () => p.done(1) });
}
const answer = (over: object = {}) => ok({ document: { type: "purchase_expense", id: "x1", number: "IEX-1", status: "posted", ...over }, entry_id: "e", journal_line_id: "l", date: "2027-01-01", currency: "SDG", exchange_rate: 1, amount: 300, tax: 51 });
describe("the form", () => {
  it("does not send what it knows is not whole", async () => {
    act.form.mockResolvedValue(ok(lists));
    const f = driveForm(<Held done={() => {}} />); await settle();
    await f.submit();
    expect(Object.keys(fields(f).errors.fields).sort()).toEqual(["account_id", "amount", "cash_account_id"]);
    expect(act.send).not.toHaveBeenCalled();
  });
  it("customs take no tax, whatever was ticked before", async () => {
    act.form.mockResolvedValue(ok(lists)); act.send.mockResolvedValue(answer());
    const f = driveForm(<Held done={() => {}} />); await settle();
    fields(f).patch({ accountId: "sea", pay: "supplier", supplierId: "s", amount: "300", withTax: true });
    expect([fields(f).taxed, fields(f).tax]).toEqual([true, "51.00"]);
    fields(f).patch({ accountId: "cus" });
    await f.submit();
    expect(act.send.mock.calls[0][0]).not.toHaveProperty("taxAmount");
  });
  it("an answer that is lost, the page reloaded, the same press: the SAME request, and its note", async () => {
    act.form.mockResolvedValue(ok(lists));
    const f = driveForm(<Held done={() => {}} />); await settle();
    fields(f).patch({ accountId: "sea", pay: "supplier", supplierId: "s", amount: "300", withTax: true });
    act.send.mockRejectedValueOnce(new Error("network"));
    await f.submit();
    expect(fields(f).errors.form).toBe(ar.purchases.newExpense.lost);
    const done = vi.fn(), again = driveForm(<Held done={done} />); await settle();
    expect([fields(again).lost, fields(again).f.amount]).toEqual([true, "300"]);
    act.send.mockResolvedValue(answer());
    await again.submit();
    expect(act.send.mock.calls[1][0]).toEqual(act.send.mock.calls[0][0]);
    expect(act.success.mock.calls[0][0]).toContain("IEX-1");
    expect([done.mock.calls.length, tab.size]).toEqual([1, 0]);
  });
  it("one that was cancelled since is not called recorded", async () => {
    act.form.mockResolvedValue(ok(lists)); act.send.mockResolvedValue(answer({ status: "cancelled" }));
    const f = driveForm(<Held done={() => {}} />); await settle();
    fields(f).patch({ accountId: "sea", pay: "supplier", supplierId: "s", amount: "300" });
    await f.submit();
    expect(fields(f).errors.form).toContain("IEX-1");
    expect(act.success).not.toHaveBeenCalled();
  });
});

describe("after a distribution is cancelled: and the expense?", () => {
  const src = (over: object) => ({ lineNo: 1, amount: 60, shares: [], hidden: false, journalLineId: "x", entryId: "e", number: "IEX-1", date: "2026-12-20", sourceType: "purchase_expense", sourceId: "b1", code: "5123", nameAr: "ن", nameEn: null, description: null, basis: "value", debit: 60, tax: 0, remaining: 0, ...over });
  const row = (sources: object[]) => ({ id: "d1", number: "EXD-1", status: "posted", amount: 60, sources }) as unknown as DistributionRow;
  it("asks of what it used whole, never of a part, a journal by hand, what is hidden, or a voucher for who may not", () => {
    const all = row([src({}), src({ sourceId: "b2", amount: 30 }), src({ sourceType: "manual", sourceId: "j" }), src({ sourceType: "voucher", sourceId: "v" }), { hidden: true, lineNo: 9, amount: 5, shares: [] }]);
    expect(wholeDocs(all, true)).toEqual([{ type: "purchase_expense", id: "b1" }, { type: "voucher", id: "v" }]);
    expect(wholeDocs(all, false)).toEqual([{ type: "purchase_expense", id: "b1" }]);
  });
  function Undo() {
    const requests = useClaimRequests({ companyId: "c", invoiceId: "i", claimId: "d1", what: "expenseCancel", userId: "me" });
    return CancelDistributionDialog({ at: { companyId: "c", userId: "me", invoiceId: "i", known: {}, branchId: "b", may: { pay: true, rate: true } }, row: row([src({}), src({ sourceType: "voucher", sourceId: "v", number: "EXP-1" })]), requests, open: true, onClose: () => {}, onAfresh: () => {}, onDone: () => {} });
  }
  const radios = (f: Driven) => f.elements().filter((e) => "legend" in e.props) as unknown as { props: { legend: string; value: string; onChange: (v: string) => void } }[];
  const confirm = async (f: Driven) => { (f.elements().find((e) => "onConfirm" in e.props)!.props.reason as { onChange: (v: string) => void }).onChange("خطأ"); await (f.elements().find((e) => "onConfirm" in e.props)!.props.onConfirm as () => unknown)(); await settle(); };
  const docs = (paid: boolean) => ok([{ type: "purchase_expense", id: "b1", number: "IEX-1", status: "posted", paid }, { type: "voucher", id: "v", number: "EXP-1", status: "posted", paid: false }]);
  it("keeps them unless told; a paid bill is not offered", async () => {
    act.docs.mockResolvedValue(docs(true)); act.cancel.mockResolvedValue(ok({}));
    const f = driveForm(<Undo />); await settle();
    expect(radios(f).map((x) => [x.props.legend, x.props.value])).toEqual([["والمصروف EXP-1؟", "keep"]]);
    await confirm(f);
    expect([act.cancel.mock.calls.length, act.voucher.mock.calls.length, act.bill.mock.calls.length]).toEqual([1, 0, 0]);
  });
  it("cancels what was chosen after the distribution, and says which stayed or is not known", async () => {
    act.docs.mockResolvedValue(docs(false)); act.cancel.mockResolvedValue(ok({})); act.bill.mockResolvedValue(fail("IN_USE", { reason: "has_settlements" })); act.voucher.mockRejectedValue(new Error("network"));
    const f = driveForm(<Undo />); await settle();
    for (const i of [0, 1]) radios(f)[i].props.onChange("cancel");
    await confirm(f);
    expect(act.cancel.mock.invocationCallOrder[0]).toBeLessThan(act.bill.mock.invocationCallOrder[0]);
    expect(act.warning.mock.calls.map((c) => c[0])).toEqual(["أُلغي التوزيع، وبقي المصروف IEX-1 غير موزّع.", "أُلغي التوزيع، ولم يصل جواب إلغاء المصروف EXP-1: افتحه لترى هل أُلغي."]);
  });
  /** every sentence of the window */
  const said = (f: Driven) => f.elements().flatMap((e) => [e.props.children].flat()).filter((x) => typeof x === "string").join(" | ");
  const W = ar.purchases.distributions;
  it("says what becomes of each as it is chosen: kept, cancelled, and both ways at once", async () => {
    act.docs.mockResolvedValue(docs(false));
    const f = driveForm(<Undo />); await settle();
    expect(said(f)).toContain("وينتظر المصروف (");
    expect(said(f)).not.toMatch(/سند الصرف EXP-1|فاتورة المصروف IEX-1/);
    radios(f)[0].props.onChange("cancel"); // the bill alone
    expect(said(f)).toContain(W.cancelBodySome);
    expect(said(f)).toContain(W.thenCancelled.purchase_expense.replace("{number}", "IEX-1"));
    expect(said(f)).not.toMatch(/وينتظر المصروف \(|سند الصرف EXP-1/);
    radios(f)[1].props.onChange("cancel");
    expect(said(f)).toContain(W.cancelBodyAll);
    expect(said(f)).toContain(W.thenCancelled.voucher.replace("{number}", "EXP-1"));
    for (const i of [0, 1]) radios(f)[i].props.onChange("keep");
    expect(said(f)).toContain("وينتظر المصروف (");
    expect(said(f)).not.toMatch(/سند الصرف EXP-1|فاتورة المصروف IEX-1/);
  });
  it("one that was paid stays, and is said to wait, whatever becomes of the other", async () => {
    act.docs.mockResolvedValue(docs(true));
    const f = driveForm(<Undo />); await settle();
    expect(said(f)).toContain(W.paidStays);
    radios(f)[0].props.onChange("cancel");
    expect(said(f)).toContain(W.cancelBodySome);
    expect(said(f)).toContain(W.paidStays);
  });
  it("the sentences stand in both languages", () => {
    for (const m of [ar, en]) for (const x of [m.purchases.distributions.cancelBodyAll, m.purchases.distributions.cancelBodySome, m.purchases.distributions.thenCancelled.voucher, m.purchases.distributions.thenCancelled.purchase_expense]) expect(x.length).toBeGreaterThan(20);
  });
  it("a distribution that is not cancelled cancels nothing else", async () => {
    act.docs.mockResolvedValue(docs(false)); act.cancel.mockResolvedValue(fail("IN_USE", { reason: "has_claims", number: "CLM-1" }));
    const f = driveForm(<Undo />); await settle();
    radios(f)[0].props.onChange("cancel");
    await confirm(f);
    expect([act.bill.mock.calls.length, act.voucher.mock.calls.length]).toEqual([0, 0]);
  });
});

describe("changed after a lost answer: the document recorded under its request is named, a bill or a voucher", () => {
  const conflict = fail("VALIDATION_FAILED", { errors: [{ field: "request_id", code: "conflict" }] });
  it.each(["purchase_expenses", "vouchers"])("%s", async (table) => {
    const was = { id: "x", label: "N-7", status: "posted" };
    const post = vi.spyOn(purchasesRepo, "postImportExpense").mockResolvedValue(conflict as never);
    const under = vi.spyOn(purchasesRepo, "recordedUnder").mockImplementation((async (t: string) => (t === table ? was : null)) as never);
    const body = { requestId: "r", accountId: "a", currency: "SDG" as const, amount: "5", payee: { type: "cash" as const, cashAccountId: "b" } };
    expect(await purchasesService.postImportExpense("c", body as never)).toMatchObject({ ok: false, detail: { recorded: was } });
    expect(under).toHaveBeenCalledWith(table, "c", "r");
    post.mockRestore(); under.mockRestore();
  });
});
