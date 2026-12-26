import type { ReactElement } from "react";
import { createTranslator } from "next-intl";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { errorMessage } from "@/lib/actions/error-message";
import { forget, snapshot, visible } from "@/components/ui/notify-store";
import { driveForm, walk } from "@/lib/__tests__/form-driver";
import { documentPlace } from "@/lib/branch/document-default";

// The warning before a cash box or a bank account goes below zero, in every form that posts such a payment: asked with the figures, a yes sends
// the same press again with them, onto the draft the first one saved; «ارجع» sends nothing and the form says that nothing was recorded.
const act = vi.hoisted(() => ({ send: vi.fn(), last: undefined as unknown, first: undefined as unknown }));
const all = vi.hoisted(() => (...names: string[]) => Object.fromEntries(names.map((n) => [n, act.send])));
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), useTranslations: (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useSearchParams: () => new URLSearchParams(), useRouter: () => ({ refresh() {}, push() {}, replace() {} }) }));
vi.mock("@/lib/hooks/useActionForm", () => ({ useActionForm: (f: (i: unknown) => unknown) => ({ submit: async (i: unknown) => (act.last = await f(i)), pending: false, fields: {}, error: errorMessage(createTranslator({ locale: "ar", messages: ar, namespace: "errors" }) as never, act.last as never), requestFailed: false, refusal: null, result: act.last }) }));
vi.mock("@/features/accounting/actions", () => ({ ...all("postExpenseAction", "postVoucherAction", "cancelVoucherAction", "postJournalAction", "reverseJournalAction"), saveJournalAction: vi.fn() }));
vi.mock("@/features/hr/actions", () => ({ ...all("createAdvanceAction", "payRunAction"), adjustLineAction: vi.fn(), approveRunAction: vi.fn(), cancelRunAction: vi.fn(), correctRunAction: vi.fn(), recalculateRunAction: vi.fn(), payslipTokenAction: vi.fn() }));
vi.mock("@/features/purchases/actions", () => ({ ...all("confirmPurchaseAction", "postPurchaseAction", "postSupplierPaymentAction"), savePurchaseDraftAction: vi.fn(), cancelPurchaseAction: vi.fn(), itemFlagsAction: vi.fn(), orderLinesAction: vi.fn(),
  supplierDebtsAction: async () => null, setSalePriceAction: vi.fn(), saveSupplierAction: vi.fn() }));
vi.mock("@/features/sales/actions", () => ({ ...all("postSaleDraftAction", "postReturnAction"), confirmSaleAction: async (i: unknown) => act.first ?? act.send(i), cancelSaleDraftAction: vi.fn(), saleRefsAction: vi.fn(), uploadPaymentAttachmentAction: vi.fn(), saveCustomerAction: vi.fn() }));

import { ExpenseForm } from "@/features/accounting/components/ExpenseForm";
import { JournalEditor } from "@/features/accounting/components/JournalEditor";
import { ReverseJournalDialog } from "@/features/accounting/components/ReverseJournalDialog";
import { VouchersManager } from "@/features/accounting/components/VouchersManager";
import { AdvanceForm } from "@/features/hr/components/AdvanceForm";
import { RunView } from "@/features/hr/components/RunView";
import { InvoiceDocActions } from "@/features/purchases/components/InvoiceDocActions";
import { PurchaseInvoiceForm } from "@/features/purchases/components/PurchaseInvoiceForm";
import { SupplierPaymentForm } from "@/features/purchases/components/SupplierPaymentForm";
import { ReturnForm } from "@/features/sales/components/ReturnForm";
import { SaleForm } from "@/features/sales/components/SaleForm";
import { NegativeCashDialog } from "../NegativeCashDialog";

const A = "b-a", BOX = "11111111-1111-4111-8111-111111111111";
const place = documentPlace([{ id: A, code: "A", nameAr: "A", isActive: true, createdAt: "2026-12-01" }], null, "ar");
const box = { id: "box", name: "box", kind: "cash" as const, currency: "SDG" as const, branchId: A };
const accountBox = { ...box, accountId: "x", code: "1", isActive: true } as never;
const warehouses = [{ id: "w", code: "W", name: "w", branchId: A }];
const suppliers = [{ id: "p", name: "p", code: "p", currency: "SDG", isActive: true, paymentTermsDays: null }] as never;
const acc = (id: string) => ({ id, code: id, nameAr: id, nameEn: null, isGroup: false, isActive: true, systemKey: null, currency: "SDG", isControl: false, isCashBox: false });
const typed = new Map<string, string>();
vi.stubGlobal("FormData", class { get(k: string) { return typed.get(k) ?? null; } getAll() { return []; } });
vi.stubGlobal("window", { location: { search: "", pathname: "/c" }, history: { replaceState() {} }, addEventListener() {}, removeEventListener() {}, requestIdleCallback: () => 0, cancelIdleCallback() {},
  sessionStorage: { getItem: () => null, setItem() {}, removeItem() {}, key: () => null, length: 0 } });

type Driven = ReturnType<typeof driveForm>;
const ui = ar.accounting, tick = () => new Promise((r) => setTimeout(r));
const byText = (f: Driven, text: string) => f.elements().find((e) => e.props.children === text && "onClick" in e.props)!.props.onClick as () => unknown;
const submit = (f: Driven) => f.submit();
const label = (f: Driven, starts: string, v: string, how: "event" | "value" = "event") => f.change(f.elements().find((e) => typeof e.props.label === "string" && e.props.label.startsWith(starts) && "onChange" in e.props)!.props.label as string, v, how);
/** the dialog of a manager, as its own form */
const inside = (el: ReactElement, prop: string) => { const m = driveForm(el); return driveForm(m.elements().find((e) => prop in e.props)!); };
const payrollLine = { id: "l", employeeId: "e", employeeCode: "E1", fullName: "و", branchId: A, net: 100, paidAmount: 0, adjustmentRows: [], salaryBasic: 100, daysServed: 30, basic: 100, overtime: 0, allowances: 0, absence: 0, late: 0, deductions: 0, adjustments: 0, advances: 0, phone: null };
const invLine = { id: "l", itemId: "i", itemCode: "S", itemName: "سكر", unitId: "u", unitName: "كيلو", factor: 1, qty: 2, unitCost: 10, discount: 0, taxId: null, batchNo: null, expiryDate: null, trackBatches: false, orderLineId: null };

const sale = () => { const f = driveForm(<SaleForm companyId="c" warehouses={warehouses} customers={[{ id: "cash", code: "0", name: "نقدي", isCash: true, currency: "SDG", priceListId: null }] as never} boxes={[box]} taxes={[]} priceLists={[]} usd={null} initialWarehouseId="w" place={place} canCancelDraft={false} />);
      (f.elements().find((e) => "lines" in e.props && "onChange" in e.props)!.props.onChange as (l: unknown[]) => void)([{ key: "k", itemId: "i", itemUnitId: "u", code: "S", name: "سكر", unitName: "كيلو", qty: "1", price: "10", taxId: null, priceIssue: null }]);
  return f;
};

/** Each form: the way to its press, and where its input keeps the draft the first press saved (none: it saves no draft). */
const forms: Record<string, { open: () => Driven; press: (f: Driven) => unknown; draft?: (i: never) => unknown }> = {
  expense: { open: () => { typed.set("amount", "5").set("kind", "k").set("box", "box"); return driveForm(<ExpenseForm companyId="c" boxes={[accountBox]} place={place} kinds={[{ id: "k", code: "5221", nameAr: "إيجار", nameEn: null }] as never} />); },
    press: submit, draft: (i: { id: string; version: string }) => [i.id, i.version] },
  "a voucher": { open: () => { typed.set("amount", "5").set("counter", "a"); return inside(<VouchersManager companyId="c" vouchers={[]} boxes={[accountBox]} place={place} accounts={[acc("a")] as never} canPost scope={null} />, "onPosted"); },
    press: submit, draft: (i: { id: string; version: string }) => [i.id, i.version] },
  "a voucher cancelled": { open: () => { typed.set("reason", "خطأ"); return driveForm(driveForm(<VouchersManager companyId="c" vouchers={[]} boxes={[accountBox]} place={place} accounts={[]} canPost scope={null} />).elements().find((e) => "onDone" in e.props && "voucher" in e.props) as ReactElement); },
    press: async (f) => { f.reprops({ voucher: { id: "v", number: "RCV-1" } }); await f.submit(); } },
  "a journal entry": { open: () => driveForm(<JournalEditor companyId="c" accounts={[acc("a"), acc("b")] as never} branches={[{ id: A, nameAr: "أ", nameEn: null }]} rate={null} defaultBranchId={A} initial={{ id: "d0", status: "draft", updatedAt: "v0", entryDate: "2026-12-01", branchId: A, description: null, lines: [{ accountId: "a", debit: "5", credit: "", memo: null }, { accountId: "b", debit: "", credit: "5", memo: null }] } as never} />),
    press: (f) => byText(f, ui.journals.post)(), draft: (i: { id: string; version: string }) => [i.id, i.version] },
  "a journal entry reversed": { open: () => { typed.set("reason", "خطأ"); return driveForm(<ReverseJournalDialog companyId="c" entryId="e" onClose={() => {}} />); }, press: submit },
  "an advance": { open: () => { const f = driveForm(<AdvanceForm companyId="c" employees={[{ value: "e", label: "e" }]} initialEmployee="e" boxes={[{ value: "box", label: "b", branchId: A }]} place={place} month="2026-12" />); label(f, ar.hr.advances.amount, "500"); return f; }, press: submit },
  "a payroll paid": { open: () => driveForm(<RunView companyId="c" run={{ id: "r", number: "PR-1", month: "2026-12-01", kind: "regular", status: "approved", branchId: null, exchangeRate: null, lines: [payrollLine] } as never} branchNames={{}} boxes={[{ value: "box", label: "b", branchId: A }] as never} place={place} can={{ prepare: true, post: true }} openCorrection={null} />),
    press: (f) => (f.elements().find((e) => e.props.title === ar.hr.run.payTitle)!.props.onSubmit as (e: unknown) => void)({ preventDefault() {} }) },
  "a supplier paid": { open: () => { const f = driveForm(<SupplierPaymentForm companyId="c" suppliers={[{ id: "p", label: "p", currency: "SDG" }]} boxes={[box]} place={place} initialSupplier="p" />); label(f, ar.purchases.pay.amount.split("{")[0].trim(), "500"); return f; }, press: submit },
  "a purchase": { open: () => driveForm(<PurchaseInvoiceForm companyId="c" mode="full" suppliers={suppliers} warehouses={warehouses} defaultWarehouseId="w" place={place} boxes={[box]} taxes={[]} usdRate={null} today="2026-12-22"
      can={{ manageSuppliers: false, prices: false, itemsManage: false, rateOverride: false, openInvoice: true }} order={{ id: "o", number: "PO-1", status: "sent", supplierId: "p", warehouseId: "w", lines: [{ ...invLine, receivedQty: 0 }] } as never} />),
    press: submit, draft: (i: { invoice: { id: string; version: string } }) => [i.invoice.id, i.invoice.version] },
  "a purchase draft": { open: () => driveForm(<InvoiceDocActions companyId="c" invoiceId="i" number={null} status="draft" supplierId="p" canPost canCancel canPrices={false} canItems={false} names={[]} usdRate={null} />), press: (f) => byText(f, ar.purchases.invoice.post)() },
  "a sales return": { open: () => { const f = driveForm(<ReturnForm companyId="c" boxes={[box]} inv={{ id: "inv", number: "INV-1", branchId: A, currency: "SDG", openAmount: "0", lines: [{ id: "l", lineNo: 1, itemName: "سكر", qty: "5", unitPrice: "10", lineTotal: "50", factor: "1", batches: [] }] } as never} />);
      (f.elements().find((e) => typeof e.props.label === "string" && e.props.label.includes("سكر"))!.props.onChange as (e: unknown) => void)({ target: { value: "1" } }); return f; }, press: submit },
  "a sale paid in dollars": { open: () => sale(),
    press: submit, draft: (i: { draftId: string; version: string }) => [i.draftId, i.version] },
  // refused for the discount first; the manager's PIN gives a token and the same draft is posted with it
  "a sale after the manager's PIN": { open: () => { act.first = { ok: false, code: "APPROVAL_REQUIRED", detail: { reason: "discount", draftId: "d1", version: "v1", context: { type: "sales_invoice", id: "d1", reason: "discount:12:44:1" } } }; return sale(); },
    press: async (f) => { await f.submit(); return (f.elements().find((e) => "onToken" in e.props)!.props.onToken as (t: string) => Promise<string | null>)("token-of-the-manager"); } },
};

const refused = (after: number, more: object = {}) => ({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "cash_account_id", code: "balance_negative", cash_account_id: BOX, name: "الخزينة", kind: "cash", currency: "SDG", balance_before: after + 500, amount: 500, balance_after: after }], ...more } });
const asked = (f: Driven) => f.elements().find((e) => "onAnswer" in e.props)?.props as { accounts: { figures: unknown }[]; again: boolean; onAnswer: (yes: boolean) => void } | undefined;
const sent = () => act.send.mock.calls.map(([i]) => i as { cashConfirm?: unknown; requestId?: string; postRequestId?: string; invoice?: { requestId: string } });
const id = (i: ReturnType<typeof sent>[number]) => i.requestId ?? i.invoice?.requestId;
beforeEach(() => { forget(); act.send.mockReset(); act.last = undefined; act.first = undefined; typed.clear(); });

describe.each(Object.entries(forms))("%s", (name, c) => {
  /** «احفظ ورحّل» of a purchase answers ok, with the draft and why its posting was refused */
  const answer = (after: number) => (name === "a purchase" ? { ok: true, data: { draftId: "d1", version: "v1", post: null, failed: refused(after) }, warnings: [] } : refused(after, c.draft ? { draftId: "d1", version: "v1" } : {}));

  it("asked with the figures; yes: the same press again with them, onto its draft; another payment in between: asked again", async () => {
    const f = c.open();
    act.send.mockResolvedValueOnce(answer(-30)).mockResolvedValueOnce(answer(-40)).mockResolvedValue({ ok: true, data: { id: "x", number: "N-1", draftId: "d1", post: { id: "x", number: "N-1" } }, warnings: [] });
    const done = c.press(f);
    await tick();
    expect(sent()).toHaveLength(1);
    expect(sent()[0].cashConfirm).toBeUndefined();
    expect(asked(f)).toMatchObject({ again: false, accounts: [{ cashAccountId: BOX, figures: { before: 470, amount: 500, after: -30 } }] });
    // Escape closes a dialog and tells every dialog it stands in: the question stands in none
    for (const e of f.elements()) if ("onClose" in e.props) expect([...walk(e.props.children as never)].filter((x) => "onAnswer" in x.props), "the question inside a dialog").toEqual([]);
    asked(f)!.onAnswer(true);
    await tick();
    expect(sent()[1].cashConfirm).toEqual([{ cashAccountId: BOX, balanceAfter: -30 }]);
    if (c.draft) expect(c.draft(sent()[1] as never)).toEqual(["d1", "v1"]);
    expect(asked(f)).toMatchObject({ again: true, accounts: [{ figures: { after: -40 } }] });
    asked(f)!.onAnswer(true);
    await tick();
    await done;
    expect(sent()[2].cashConfirm).toEqual([{ cashAccountId: BOX, balanceAfter: -40 }]);
    expect(new Set(sent().map(id)).size, "one request id for the three").toBe(1);
    expect(asked(f)).toBeUndefined();
  });

  it("«ارجع»: nothing more is sent, the form says so, and the question is asked anew at the next press", async () => {
    const f = c.open();
    act.send.mockResolvedValue(answer(-30));
    const back = c.press(f);
    await tick();
    asked(f)!.onAnswer(false);
    const said = await back;
    await tick();
    expect(sent()).toHaveLength(1);
    expect(asked(f)).toBeUndefined();
    // that nothing was recorded, and that he can press again and confirm: on the form, or in the PIN's dialog, which shows what its press answers
    const shown = [said, ...visible(snapshot()).map((n) => n.text), ...f.elements().flatMap((e) => Object.values(e.props).flat())];
    expect(shown).toContain(ar.errors.form.cash_account_id.balance_negative);
    void c.press(f);
    await tick();
    expect(sent()).toHaveLength(2);
    expect(sent()[1].cashConfirm).toBeUndefined();
    expect(asked(f)).toMatchObject({ again: false });
  });

  it("any other answer, and none at all, is the form's as before", async () => {
    for (const r of [{ ok: false, code: "PERIOD_CLOSED" }, undefined]) {
      act.send.mockReset().mockResolvedValue(r);
      const f = c.open();
      await c.press(f);
      await tick();
      expect(sent()).toHaveLength(1);
      expect(asked(f)).toBeUndefined();
    }
  });
});

describe("a supplier paid above what he is owed (T014-3)", () => {
  const above = (owed: number, surplus: number) => ({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "amount", code: "exceeds_owed", currency: "SDG", owed, surplus }] } });
  const question = (f: Driven) => f.elements().find((e) => "onAnswer" in e.props && "asked" in e.props)?.props as { asked: { owed: string; paid: string; surplus: string }; again: boolean; onAnswer: (yes: boolean) => void } | undefined;
  const boxAsked = (f: Driven) => f.elements().find((e) => "onAnswer" in e.props && "accounts" in e.props)?.props as { onAnswer: (yes: boolean) => void } | undefined;

  it("asked about the surplus, then about the box; the last press carries both, under one request id, and the form says what the server left on his account", async () => {
    const f = forms["a supplier paid"].open();
    act.send.mockResolvedValueOnce(above(100, 400)).mockResolvedValueOnce(refused(-30)).mockResolvedValue({ ok: true, data: { id: "x", number: "PAY-1", unallocated: 450, currency: "SDG" }, warnings: [] });
    const done = f.submit();
    await tick();
    expect(question(f)).toMatchObject({ asked: { owed: "100.00", paid: "500.00", surplus: "400.00" }, again: false });
    question(f)!.onAnswer(true);
    await tick();
    expect(question(f)).toBeUndefined();
    boxAsked(f)!.onAnswer(true);
    await tick();
    await done;
    expect(sent().map((i) => [(i as { confirmSurplus?: string }).confirmSurplus, i.cashConfirm])).toEqual([[undefined, undefined], ["400.00", undefined], ["400.00", [{ cashAccountId: BOX, balanceAfter: -30 }]]]);
    expect(new Set(sent().map(id)).size).toBe(1);
    // the server's figure, not the 400 he was asked about
    expect(visible(snapshot()).map((n) => n.text).join(" ")).toContain("ومنه 450 ج.س"); // a note (T014-2)
  });

  it("«ارجع»: one press, and the amount says that nothing was recorded", async () => {
    const f = forms["a supplier paid"].open();
    act.send.mockResolvedValue(above(100, 400));
    const done = f.submit();
    await tick();
    question(f)!.onAnswer(false);
    await done;
    await tick();
    expect(sent()).toHaveLength(1);
    // the amount's own error, not the general one drawn above it (ErrorAlert, T014-2)
    expect(f.elements().filter((e) => "label" in e.props && typeof e.props.error === "string").map((e) => e.props.error).join(" ")).toContain("لم يُسجَّل شيء");
  });
});

describe("the dialog", () => {
  const text = (accounts: Parameters<typeof NegativeCashDialog>[0]["accounts"], again = false) => renderToStaticMarkup(<NegativeCashDialog accounts={accounts} again={again} onAnswer={() => {}} />).replace(/<[^>]+>/g, "|").replace(/\|+/g, "|");
  it("says the balance now, the amount and what is left, in the account's currency", () => {
    const t = text([{ cashAccountId: BOX, name: "خزينة الدولار", kind: "cash", currency: "USD", figures: { before: 0, amount: 75.5, after: -75.5 } }]);
    for (const x of ["الرصيد لا يكفي", "الخزينة «خزينة الدولار» لا يكفي رصيدها لهذا المبلغ، وتصير تحت الصفر بعد تسجيله.", "|الرصيد الآن|0.00 $|", "|المبلغ|75.50 $|", "|الرصيد بعده|-75.50 $|", "|سجّل رغم ذلك|", "|ارجع|"]) expect(t).toContain(x);
    expect(t).not.toContain(ar.negativeCash.again);
  });
  it("no figures for who may not see them; the new ones are said to be new", () => {
    const t = text([{ cashAccountId: BOX, name: "بنك", kind: "bank", currency: "SDG", figures: null }], true);
    expect(t).toContain("الحساب «بنك» لا يكفي رصيده");
    expect(t).toContain(ar.negativeCash.again);
    expect(t).not.toContain("الرصيد الآن");
  });
});
