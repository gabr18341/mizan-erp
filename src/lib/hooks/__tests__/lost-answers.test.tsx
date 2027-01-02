import { beforeEach, describe, expect, it, vi } from "vitest";
import type { ReactElement } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { documentPlace } from "@/lib/branch/document-default";
import { driveForm } from "@/lib/__tests__/form-driver";
import { useCreateOnce } from "../useCreateOnce";

// Every form that creates a record, pressed with a lost answer, edited and pressed again (idempotency PR, audit.md): the second press must
// carry what lets the server find the first (one request id; an invite and a payroll run, the names already sent), a refusal that names the earlier record must stay
// on the screen through further edits, and only the press after it is a new record.
const act = vi.hoisted(() => { const send = vi.fn(); return { send, refresh: vi.fn(), added: vi.fn(), push: vi.fn(), replace: vi.fn(), last: undefined as unknown, said: [] as unknown[] }; });
const all = vi.hoisted(() => (names: string[]) => Object.fromEntries(names.map((n) => [n, act.send])));
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string, v?: unknown) => { if (v) act.said.push([k, v]); return k; }, { has: () => true, raw: (k: string) => k }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useSearchParams: () => new URLSearchParams(), useRouter: () => ({ refresh: act.refresh, push: act.push, replace: act.replace }) }));
vi.mock("@/lib/hooks/useActionForm", () => ({ useActionForm: (f: (i: unknown) => unknown) => ({ submit: async (i: unknown) => (act.last = await f(i)), pending: false, fields: {}, error: null, requestFailed: false, refusal: null, result: act.last }) }));
vi.mock("@/features/sales/actions", () => ({ ...all(["postReceiptAction", "postReturnAction", "setCustomerOpeningAction", "saveCustomerAction"]), customerDebtsAction: async () => null, undoCustomerOpeningAction: vi.fn(), deactivateCustomerAction: vi.fn() }));
vi.mock("@/features/sales/quote-actions", () => ({ saveQuoteAction: (_c: string, i: unknown) => act.send(i) }));
vi.mock("@/features/purchases/actions", () => ({ ...all(["confirmPurchaseAction", "savePurchaseDraftAction", "postPurchaseReturnAction", "postSupplierPaymentAction", "setSupplierOpeningAction", "saveOrderAction", "saveSupplierAction", "postClaimAction", "settleClaimAction", "cancelClaimAction", "cancelSettlementAction"]),
  itemFlagsAction: vi.fn(), orderLinesAction: vi.fn(), itemBatchesAction: vi.fn(), supplierDebtsAction: async () => null, undoSupplierOpeningAction: vi.fn(), ...all(["applyPartyImportAction"]), validatePartyImportAction: async () => ({ ok: true, data: { valid: true, errors: [], rows: 1, openings: 0, warnings: [] } }), deactivateSupplierAction: vi.fn() }));
vi.mock("@/features/hr/actions", () => ({ ...all(["createAdvanceAction", "saveEmployeeAction", "setSalaryAction", "setComponentAction", "saveLeaveTypeAction", "saveDepartmentAction", "adjustLineAction", "applyEmployeesImportAction"]),
  validateEmployeesImportAction: async () => ({ ok: true, data: { valid: true, errors: [] } }), importAttendanceAction: vi.fn(), savePayComponentAction: vi.fn(), saveHrSettingsAction: vi.fn(),
  recalculateRunAction: vi.fn(), approveRunAction: vi.fn(), cancelRunAction: vi.fn(), correctRunAction: vi.fn(), createRunAction: act.send, payRunAction: vi.fn(), payslipTokenAction: vi.fn() }));
vi.mock("@/features/accounting/actions", () => ({ ...all(["postExpenseAction", "postVoucherAction", "saveJournalAction", "postJournalAction", "upsertTaxAction", "upsertCashAccountAction", "createAccountAction"]), cancelVoucherAction: vi.fn(), reverseJournalAction: act.send, renameAccountAction: vi.fn(), deactivateAccountAction: vi.fn() }));
vi.mock("@/features/inventory/actions", () => ({ ...all(["applyOpeningAction", "saveUnitAction", "saveCategoryAction", "savePriceListAction", "saveVoucherReasonAction", "saveItemAction", "importItemsAction"]),
  generateBarcodeAction: act.send, saveTransferAction: act.send, setBranchPriceAction: vi.fn(), validateImportAction: async () => ({ ok: true, data: { valid: true, errors: [], rows: 1 } }), validateOpeningAction: async () => ({ ok: true, data: { valid: true, errors: [], rows: 1, items: 1 } }), bulkPriceAction: vi.fn() }));
vi.mock("@/features/platform/actions", () => ({ ...all(["upsertBranchAction", "upsertWarehouseAction", "inviteMemberAction", "adminExtendAction", "createCompanyAction"]), adminActivateAction: vi.fn(), adminSuspendAction: vi.fn(), adminFindMemberAction: vi.fn(), adminClearPinsAction: vi.fn(), suspendMemberAction: vi.fn(), clearPosPinAction: vi.fn(), reissueInviteAction: vi.fn(), cancelInviteAction: vi.fn(),
  reactivateMemberAction: vi.fn(), clearPinAction: vi.fn(), updateMemberAction: vi.fn() }));
vi.mock("@/features/billing/actions", () => ({ ...all(["submitSubscriptionRequestAction", "upsertPlanAction", "upsertPaymentMethodAction"]), uploadSubscriptionReceiptAction: vi.fn(), approveSubscriptionRequestAction: vi.fn(), rejectSubscriptionRequestAction: vi.fn(), setPlatformSettingsAction: vi.fn(), openSubscriptionReceiptAction: vi.fn() }));
// the file as it was parsed: `file.name` picks the row
vi.mock("@/features/inventory/components/import-file", () => ({ checkImportFile: () => null }));
vi.mock("@/features/inventory/components/import-parser", async (real) => ({ ...(await real<object>()), readImportFile: async (f: { name: string }) => [["name"], [f.name]],
  tableToRows: (t: string[][]) => ({ rows: [{ code: t[1][0] }], lines: [2], problems: [] }) }));
vi.mock("@/features/purchases/party-import-model", async (real) => ({ ...(await real<object>()), partyRows: (_k: string, t: string[][]) => ({ rows: [{ name: t[1][0] }], lines: [2], problems: [] }) }));
vi.mock("@/features/hr/hr-import-model", async (real) => ({ ...(await real<object>()), hrRows: (_k: string, t: string[][]) => ({ rows: [{ full_name: t[1][0] }], lines: [2], problems: [] }) }));

import { CashAccountsManager } from "@/features/accounting/components/CashAccountsManager";
import { ChartOfAccounts } from "@/features/accounting/components/ChartOfAccounts";
import { ExpenseForm } from "@/features/accounting/components/ExpenseForm";
import { JournalEditor } from "@/features/accounting/components/JournalEditor";
import { ReverseJournal } from "@/features/accounting/components/ReverseJournal";
import { TaxesManager } from "@/features/accounting/components/TaxesManager";
import { VouchersManager } from "@/features/accounting/components/VouchersManager";
import { AdminMethods, AdminPlans, AdminRequests } from "@/features/billing/components/AdminBilling";
import { SubscriptionPanel } from "@/features/billing/components/SubscriptionPanel";
import { AdvanceForm } from "@/features/hr/components/AdvanceForm";
import { EmployeeForm } from "@/features/hr/components/EmployeeForm";
import { HrImport } from "@/features/hr/components/HrImport";
import { HrSettingsForm } from "@/features/hr/components/HrSettingsForm";
import { PayPanel } from "@/features/hr/components/PayPanel";
import { RunCreate } from "@/features/hr/components/RunCreate";
import { RunView } from "@/features/hr/components/RunView";
import { CategoriesManager } from "@/features/inventory/components/CategoriesManager";
import { ItemForm } from "@/features/inventory/components/ItemForm";
import { ItemsImport } from "@/features/inventory/components/ItemsImport";
import { PriceListsManager } from "@/features/inventory/components/PriceListsManager";
import { UnitsManager } from "@/features/inventory/components/UnitsManager";
import { VoucherReasons } from "@/features/inventory/components/settings/VoucherReasons";
import { TransferEditor } from "@/features/inventory/components/stock/TransferEditor";
import { OpeningEntry } from "@/features/inventory/components/stock/OpeningEntry";
import { AdminCompanies, AdminEnding } from "@/features/platform/components/AdminCompanies";
import { BranchesManager } from "@/features/platform/components/BranchesManager";
import { MembersManager } from "@/features/platform/components/MembersManager";
import { OnboardingWizard } from "@/features/platform/components/OnboardingWizard";
import { WarehousesManager } from "@/features/platform/components/WarehousesManager";
import { useClaimRequests } from "@/features/purchases/components/ClaimButtons";
import * as claimDialogs from "@/features/purchases/components/ClaimDialogs";
import { OrderForm } from "@/features/purchases/components/OrderForm";
import { PartyImport } from "@/features/purchases/components/PartyImport";
import { PurchaseInvoiceForm } from "@/features/purchases/components/PurchaseInvoiceForm";
import { ReturnForm as PurchaseReturnForm } from "@/features/purchases/components/ReturnForm";
import { SupplierForm } from "@/features/purchases/components/SupplierForm";
import { SupplierOpening } from "@/features/purchases/components/SupplierOpening";
import { SupplierPaymentForm } from "@/features/purchases/components/SupplierPaymentForm";
import { SupplierQuickAdd } from "@/features/purchases/components/SupplierQuickAdd";
import { CollectForm } from "@/features/sales/components/CollectForm";
import { CustomerForm } from "@/features/sales/components/CustomerForm";
import { CustomerOpening } from "@/features/sales/components/CustomerOpening";
import { CustomerQuickAdd } from "@/features/sales/components/CustomerQuickAdd";
import { QuoteForm } from "@/features/sales/components/QuoteForm";
import { ReturnForm } from "@/features/sales/components/ReturnForm";

const A = "b-a";
const place = documentPlace([{ id: A, code: "A", nameAr: "A", isActive: true, createdAt: "2026-12-01" }], null, "ar");
const box = { id: "box", name: "box", kind: "cash" as const, currency: "SDG" as const, branchId: A };
const suppliers = [{ id: "p", name: "p", code: "p", currency: "SDG", isActive: true, paymentTermsDays: null }] as never;
const warehouses = [{ id: "w", code: "W", name: "w", branchId: A }];
const names = [{ id: A, name: "أ" }];
vi.stubGlobal("document", { querySelector: () => null, querySelectorAll: () => [] }); // no date on the screen that cannot be read (unread-date.ts)
vi.stubGlobal("window", { location: { search: "", pathname: "/c" }, history: { replaceState() {} }, addEventListener() {}, removeEventListener() {}, requestIdleCallback: () => 0, cancelIdleCallback() {},
  sessionStorage: { getItem: () => null, setItem() {}, removeItem() {}, key: () => null, length: 0 } });
// an uncontrolled form's fields, as FormData reads them
const typed = new Map<string, string>();
vi.stubGlobal("FormData", class { get(k: string) { return typed.get(k) ?? null; } getAll() { return []; } });

type Driven = ReturnType<typeof driveForm>;
type Case = { form: () => ReactElement; type: (f: Driven) => void; edit: (f: Driven) => void; press?: (f: Driven) => Promise<unknown> };
const lineL = { id: "l", itemId: "i", itemCode: "S", itemName: "سكر", unitId: "u", unitName: "كيلو", factor: 1, qty: 2, unitCost: 10, discount: 0, taxId: null, batchNo: null, expiryDate: null, trackBatches: false, orderLineId: null };
const labelled = (f: Driven, label: string) => f.elements().find((e) => e.props.label === label && "onChange" in e.props)!.props.onChange as (v: unknown) => void;
const click = (label: string) => async (f: Driven) => { await (f.elements().find((e) => e.props.children === label && "onClick" in e.props)!.props.onClick as () => unknown)(); await new Promise((r) => setTimeout(r)); };
const press = (label: string) => (m: Driven) => (m.elements().find((e) => e.props.children === label && "onClick" in e.props)!.props.onClick as () => void)();
const set = (label: string, v: string, how: "event" | "value" = "event") => (f: Driven) => f.change(label, v, how);
const nothing = () => {};
// the page holds a dialog's requests; the driver runs one component, so the two are one here
const held = <P extends { requests: ReturnType<typeof useClaimRequests> }>(Dialog: (p: P) => ReactElement) => function Held(p: Omit<P, "requests">) { return Dialog({ ...p, requests: useClaimRequests(null) } as P); };
const CloseRestDialog = held(claimDialogs.CloseRestDialog), SettleDialog = held(claimDialogs.SettleDialog), UndoDialog = held(claimDialogs.UndoDialog);
const claim = { id: "k", number: "CLM-1", status: "open", branchId: "b-a", supplierId: "p", supplierName: "p", invoiceId: "inv", invoiceNumber: "PUR-1", date: "2026-12-22", currency: "SDG", amount: 100, tax: 0, open: 100, openTax: 0, freight: 0, openFreight: 0,
  lastSettlement: { id: "s", outcome: "accepted", amount: 100, tax: 0 }, requests: [] as string[] } as const;
const confirmOf = (f: Driven) => f.elements().find((e) => "onConfirm" in e.props)!.props as { onConfirm: () => unknown; reason?: { onChange: (v: string) => void } };
const reason = (v: string) => (f: Driven) => confirmOf(f).reason!.onChange(v);
const confirmed = async (f: Driven) => { await confirmOf(f).onConfirm(); await new Promise((r) => setTimeout(r)); };

const documents: Record<string, Case> = {
  "customer collection": { form: () => <CollectForm companyId="c" debtors={[{ id: "c1", label: "c1", currency: "SDG" }]} boxes={[box]} place={place} />, type: set("amount", "500"), edit: set("amount", "600") },
  "supplier payment": { form: () => <SupplierPaymentForm companyId="c" suppliers={[{ id: "p", label: "p", currency: "SDG" }]} boxes={[box]} place={place} />, type: set("amount", "500"), edit: set("reference", "TX") },
  "employee advance": { form: () => <AdvanceForm companyId="c" employees={[{ value: "e", label: "e" }]} initialEmployee="e" boxes={[{ value: "box", label: "b", branchId: A }]} place={place} month="2026-12" />, type: set("amount", "500"), edit: set("amount", "600") },
  expense: { form: () => <ExpenseForm companyId="c" boxes={[{ ...box, accountId: "x", code: "1", isActive: true } as never]} place={place} kinds={[{ id: "k", code: "5221", nameAr: "إيجار", nameEn: null }] as never} />,
    type: () => { typed.set("amount", "5").set("kind", "k").set("box", "box"); }, edit: () => { typed.set("notes", "وقود"); } },
  "purchase invoice": { form: () => <PurchaseInvoiceForm companyId="c" mode="full" suppliers={suppliers} warehouses={warehouses} defaultWarehouseId="w" place={place} boxes={[box]} taxes={[]} usdRate={null} today="2026-12-22"
    can={{ manageSuppliers: false, prices: false, itemsManage: false, rateOverride: false, openInvoice: true }} order={{ id: "o", number: "PO-1", status: "sent", supplierId: "p", warehouseId: "w", lines: [{ ...lineL, receivedQty: 0 }] } as never} />, type: nothing, edit: set("notes", "x") },
  "purchase return": { form: () => <PurchaseReturnForm companyId="c" invoice={null} kind="price_credit" suppliers={suppliers} branches={names} warehouses={warehouses} defaultWarehouseId="w" place={place} defaultBranchId={A} taxes={[]} />,
    type: (f) => { f.change("supplier", "p", "value"); f.change("amount", "50"); }, edit: set("amount", "60"),
    press: async (f) => { await f.submit(); await (f.elements().find((e) => "onConfirm" in e.props)!.props.onConfirm as () => unknown)(); await new Promise((r) => setTimeout(r)); } },
  "claim on a supplier": { form: () => <CloseRestDialog companyId="c" invoice={{ id: "inv", currency: "SDG" }} lines={[{ lineId: "l", itemName: "سكر", unitId: "u", unitName: "كيلو", open: 5 }]} open onClose={nothing} onDone={nothing} />, type: nothing, edit: set("notes", "x") },
  "a supplier's answer to a claim": { form: () => <SettleDialog companyId="c" claim={claim} open onClose={nothing} onDone={nothing} />, type: set("amountOf", "50"), edit: set("amountOf", "60") },
  "cancel of a claim": { form: () => <UndoDialog companyId="c" claim={claim} what="claim" open onClose={nothing} onDone={nothing} />, type: reason("خطأ"), edit: reason("خطأ آخر"), press: confirmed },
  "cancel of a claim's settlement": { form: () => <UndoDialog companyId="c" claim={claim} what="answer" open onClose={nothing} onDone={nothing} />, type: reason("خطأ"), edit: reason("خطأ آخر"), press: confirmed },
  "purchase order": { form: () => <OrderForm companyId="c" suppliers={suppliers} warehouses={warehouses} defaultWarehouseId="w" place={place} today="2026-12-22" canManageSuppliers={false} order={{ supplierId: "p", warehouseId: "w", expectedDate: null, notes: "", lines: [lineL] } as never} />,
    type: nothing, edit: set("notes", "x"), press: async (f) => { await f.submit(); await new Promise((r) => setTimeout(r)); } },
  "supplier opening": { form: () => <SupplierOpening companyId="c" supplier={{ id: "s", currency: "SDG", isActive: true }} opening={null} canSet isOwner branches={names} defaultBranchId={A} />, type: set("amount", "500"), edit: set("amount", "600") },
  "customer opening": { form: () => <CustomerOpening companyId="c" customer={{ id: "s", currency: "SDG", isCash: false, isActive: true, paymentTermsDays: null }} opening={null} canSet isOwner branches={names} defaultBranchId={A} />, type: set("amountN", "500"), edit: set("amountN", "600") },
  "sales return": { form: () => <ReturnForm companyId="c" boxes={[box]} inv={{ id: "inv", number: "INV-1", branchId: A, currency: "SDG", openAmount: "0", lines: [{ id: "l", lineNo: 1, itemName: "سكر", qty: "5", unitPrice: "10", lineTotal: "50", factor: "1", batches: [] }] } as never} />,
    type: set("qty سكر", "1"), edit: set("qty سكر", "2") },
  quote: { form: () => <QuoteForm companyId="c" branches={names} customers={[{ id: "c1", code: "1", name: "c1", isCash: true, currency: "SDG", priceListId: null }] as never} taxes={[]} priceLists={[]} usdRate={null} initialBranchId={A} today="2026-12-22" canManageCustomers={false} canOverridePrice={false} /> as ReactElement,
    type: (f) => (f.elements().find((e) => "lines" in e.props && "onChange" in e.props)!.props.onChange as (l: unknown[]) => void)([{ key: "k", itemId: "i", itemUnitId: "u", code: "S", name: "سكر", unitName: "كيلو", qty: "1", price: "10", taxId: null, priceIssue: null }]), edit: set("notes", "x") },
  journal: { form: () => <JournalEditor companyId="c" accounts={[{ id: "a", code: "1", nameAr: "a", nameEn: null, isGroup: false, isActive: true, systemKey: null, currency: "SDG" }, { id: "b", code: "2", nameAr: "b", nameEn: null, isGroup: false, isActive: true, systemKey: null, currency: "SDG" }] as never} branches={[{ id: A, nameAr: "أ", nameEn: null }]} rate={null} defaultBranchId={A} />,
    type: set("description", "إيجار"), edit: set("description", "إيجار ديسمبر"), press: click("saveDraft") },
  "opening stock": { form: () => <OpeningEntry companyId="c" warehouseCodes={[{ code: "W", label: "w", branchId: A }]} defaultWarehouseCode="W" place={place} cost={{ unitCost: "c" } as never} preview={{ rows: [{ key: "1", warehouseCode: "W", itemCode: "S", unit: "كيلو", qty: "5", unitCost: "1", batchNo: "", expiryDate: "" }] }} />,
    type: nothing, edit: (f) => labelled(f, f.elements().find((e) => typeof e.props.label === "string" && e.props.label.startsWith("qty") && "onChange" in e.props)!.props.label as string)("6"),
    press: async (f) => { await click("validate")(f); await (f.elements().find((e) => "onConfirm" in e.props)!.props.onConfirm as () => unknown)(); await new Promise((r) => setTimeout(r)); } },
};

// an import: the file is corrected and read again between the two presses
const file = (name: string) => (f: Driven) => { (f.elements().find((e) => "onFile" in e.props)!.props.onFile as (x: unknown) => void)({ name }); };
const settle = () => new Promise((r) => setTimeout(r, 5));
const importPress = (label: string) => async (f: Driven) => { await settle(); await click(label)(f); };
documents["customers import"] = { form: () => <PartyImport companyId="c" kind="customers" listHref="/c/sales/customers" />, type: file("a.csv"), edit: file("b.csv"), press: importPress("apply.customers") };
documents["employees import"] = { form: () => <HrImport companyId="c" kind="employees" listHref="/c/hr/employees" />, type: file("a.csv"), edit: file("b.csv"), press: importPress("apply.employees") };

const nativeFile = (name: string) => (f: Driven) => { (f.elements().find((e) => e.props.type === "file")!.props.onChange as (x: unknown) => void)({ target: { files: [{ name }], value: "" } }); };
documents["items import"] = { form: () => <ItemsImport companyId="c" canManage />, type: nativeFile("a.csv"), edit: nativeFile("b.csv"), press: importPress("apply") };
// a request whose credit covers it: no transfer to type
documents["subscription request"] = { form: () => <SubscriptionPanel companyId="c" today="2026-12-22" data={{ company: { planCode: "basic", extraBranches: 0, extraUsers: 0, endsAt: "2026-12-30", writeUntil: "2027-01-05", state: "active", referenceCode: "R", maxBranches: 1, maxUsers: 1 },
  usage: { branches: 1, users: 1, terminals: 0 }, plans: [{ code: "basic", name: "b", currency: "SDG", priceMonthly: 10, priceYearly: 100, maxBranches: 1, maxUsers: 1, maxTerminals: 1, extraBranchMonthly: null, extraUserMonthly: null }], methods: [],
  requests: [], current: null, currentQueued: false, now: "2026-12-22T10:00:00Z", credit: { balances: [{ currency: "SDG", balance: 1000 }], movements: [] }, whatsappNumber: null } as never} />,
  type: nothing, edit: (f) => { (f.elements().find((e) => e.props.name === "period")!.props.onChange as (v: string) => void)("year"); }, press: async (f) => { await f.submit(); await settle(); } };

const type = (f: Driven, c: Case) => { c.type(f); return c.press ?? ((g: Driven) => g.submit()); };
const said = (f: Driven) => f.elements().filter((e) => e.type === RecordedBefore).map((e) => e.props.answer).filter(Boolean);
/** What the action got: a request id wherever the form puts it, or the names sent before. */
const sent = () => act.send.mock.calls.map(([i]) => i as { requestId?: string; postRequestId?: string; invoice?: { requestId: string }; earlier?: { names: string[] } });
const ids = () => sent().map((i) => i.requestId ?? i.invoice?.requestId);
beforeEach(() => { vi.clearAllMocks(); act.send.mockReset(); typed.clear(); act.last = undefined; });

describe("a document after a lost answer and an edit: the same request id, so the server can never record it twice", () => {
  const conflict = { ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "request_id", code: "conflict" }], recorded: { id: "d1", label: "N-1", status: "posted" } } };
  it.each(Object.entries(documents))("%s", async (_name, c) => {
    const f = driveForm(c.form());
    const press = type(f, c);
    act.send.mockResolvedValue(undefined); // the answer was lost
    await press(f);
    expect(act.send).toHaveBeenCalledTimes(1);
    c.edit(f);
    act.send.mockResolvedValue(conflict);
    await press(f);
    expect(ids()[0]).toMatch(/^[0-9a-f-]{36}$/);
    expect(ids()[1]).toBe(ids()[0]);
    // said, and not taken away by an edit: the next press records one more
    expect(said(f)).toEqual([conflict]);
    c.type(f);
    expect(said(f)).toEqual([conflict]);
    act.send.mockResolvedValue(undefined);
    await press(f);
    expect(ids()[2]).not.toBe(ids()[0]);
    expect(said(f)).toEqual([]);
  });

  it("the purchase invoice keeps its post's id too, saves a draft under the same id, and after the refusal starts over with no draft", async () => {
    const f = driveForm(documents["purchase invoice"].form());
    act.send.mockResolvedValueOnce({ ok: true, data: { draftId: "d1", post: null, failed: { ok: false, code: "PERIOD_CLOSED" } }, warnings: [] });
    await f.submit();
    f.change("notes", "x");
    act.send.mockResolvedValue(undefined);
    await click("saveDraft")(f);
    await f.submit();
    const s = sent() as { postRequestId?: string; invoice: { id?: string; requestId: string } }[];
    expect(new Set(s.map((x) => x.invoice.requestId)).size).toBe(1);
    expect(s[2].postRequestId).toBe(s[0].postRequestId);
    expect(s[2].invoice.id).toBe("d1");
    act.send.mockResolvedValue({ ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "posted", by: "changed", recorded: { id: "d1", label: "PI-1", status: "posted" } } });
    await f.submit();
    await f.submit();
    const next = sent()[4] as typeof s[0];
    expect(next.invoice).not.toHaveProperty("id");
    expect([next.invoice.requestId, next.postRequestId]).not.toContain(s[0].invoice.requestId);
    expect(next.postRequestId).not.toBe(s[0].postRequestId);
  });
});

// the dialogs a document form opens: the form holds what a lost answer left
function HeldCustomer() { return <CustomerQuickAdd companyId="c" doc="invoice" once={useCreateOnce()} open onClose={() => {}} onAdded={act.added} defaultType="individual" />; }
function HeldSupplier() { return <SupplierQuickAdd companyId="c" once={useCreateOnce()} open onClose={() => {}} onAdded={act.added} />; }
/** The dialog as the form that holds it draws it now, opened anew. */
const dialogOf = (held: Driven) => driveForm(held.elements().find((e) => "onAdded" in e.props)!);

const creates: Record<string, Case & { first: string }> = {
  customer: { form: () => <CustomerForm companyId="c" customer={null} branches={names} priceLists={[]} canManage memberAllBranches back={null} focus={null} />, first: "علي", type: set("name", "علي"), edit: set("name", "علي أحمد") },
  supplier: { form: () => <SupplierForm companyId="c" supplier={null} canManage /> as ReactElement, first: "مورد", type: set("name", "مورد"), edit: set("name", "مورد 2") },
  employee: { form: () => <EmployeeForm contact={null} companyId="c" employee={null} branches={[{ value: A, label: "أ" }]} departments={[]} members={[]} defaultBranchId={A} today="2026-12-22" canManage /> as ReactElement, first: "سارة", type: set("name", "سارة"), edit: set("name", "سارة علي") },
  tax: { form: () => <TaxesManager companyId="c" taxes={[]} accounts={[]} canManage /> as ReactElement, first: "ضريبة", type: () => { typed.set("name", "ضريبة"); }, edit: () => { typed.set("name", "ضريبة 2"); } },
  salary: { form: () => <PayPanel companyId="c" employeeId="e" hiredOn="2026-01-01" today="2026-12-22" salaries={[]} components={[]} catalog={[]} canWrite />, first: "2026-01-01",
    type: (f) => { void click("set")(f); f.change("basic", "1000"); }, edit: set("from", "2026-02-01", "value") },
};

/** «this id made something else», with the record it made */
const other = (label = "n", status = "made") => ({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "request_id", code: "conflict" }], recorded: { id: "x", label, status } } });
const UUID = /^[0-9a-f-]{36}$/;
/** two presses of one record, then (`third`) one of another */
const oneId = (third = false) => {
  const x = ids();
  expect(x[0]).toMatch(UUID);
  expect(x[1]).toBe(x[0]);
  if (third) { expect(x[2]).toMatch(UUID); expect(x[2]).not.toBe(x[0]); }
  for (const i of sent()) expect(i).not.toHaveProperty("earlier");
};

describe("a create: after a lost answer and an edit the press carries the same request id, the record named stays on the screen, and the press after it is another record", () => {
  it.each(Object.entries(creates))("%s", async (_name, c) => {
    const f = driveForm(c.form());
    const press = type(f, c);
    act.send.mockResolvedValue(undefined);
    await press(f);
    c.edit(f);
    const made = other(c.first);
    act.send.mockResolvedValue(made);
    await press(f);
    expect(said(f)).toEqual([made]);
    c.type(f);
    expect(said(f)).toEqual([made]);
    await press(f);
    oneId(true);
  });
});

/** The settings screens that add from their own form: the same, whatever their fields are called. */
const settings: Record<string, Case & { first: string }> = {
  branch: { form: () => <BranchesManager companyId="c" branches={[]} />, first: "B1", type: () => { typed.set("code", "B1").set("nameAr", "x"); }, edit: () => { typed.set("code", "B2"); } },
  "cash box": { form: () => <CashAccountsManager companyId="c" boxes={[]} branches={[]} canManage defaultBranchId={A} />, first: "خزينة", type: () => { typed.set("name", "خزينة").set("kind", "cash").set("branch", A).set("currency", "SDG"); }, edit: () => { typed.set("name", "خزينة 2"); } },
  "member invite": { form: () => <MembersManager companyId="c" companyName="c" currentUserId="u" members={[]} branches={[]} />, first: "a@example.com", type: () => { typed.set("email", "A@example.com").set("role", "cashier"); }, edit: () => { typed.set("email", "b@example.com"); } },
  item: { form: () => <ItemForm companyId="c" detail={null} categories={[]} units={[{ id: "u", nameAr: "u", nameEn: null, isActive: true, allowsFractions: false }] as never} priceLists={[]} taxes={[]} branches={[]} canManage canPrices costVisible={false} costLabels={{} as never} />,
    first: "S1", type: set("code", "S1"), edit: set("code", "S2") },
};
describe("a setting or an item is added once too", () => {
  const made = other();
  it.each(Object.entries(settings))("%s", async (_name, c) => {
    const f = driveForm(c.form());
    const press = type(f, c);
    // the form whose dialog is opened first
    act.send.mockResolvedValue(undefined);
    if (_name === "cash box") await click("add")(f);
    await press(f);
    c.edit(f);
    // an invite's RPC takes no id: it says the names sent
    const answer = _name === "member invite" ? { ok: false, code: "DUPLICATE", detail: { field: "earlier", recorded: { id: "x", label: "n", status: "found" } } } : made;
    act.send.mockResolvedValue(answer);
    await press(f);
    if (_name === "member invite") expect(sent().map((x) => x.earlier?.names)).toEqual([undefined, [c.first]]);
    else oneId();
    expect(said(f)).toEqual([answer]);
    // a list on the screen shows the earlier record at once; the item form has none, its message links to the item
    if (_name !== "item") expect(act.refresh).toHaveBeenCalled();
  });

  // the dialogs that are made anew at each opening: closing one after a lost answer must not forget what it sent
  type Dialog = { manager: () => ReactElement; dialog: string; add: (m: Driven) => void; fill: (d: Driven, v: string) => void };
  const dialogs: Record<string, Dialog> = {
    unit: { manager: () => <UnitsManager companyId="c" units={[]} canManage />, dialog: "UnitDialog", add: press("add"), fill: (d, v) => d.change("nameAr", v) },
    category: { manager: () => <CategoriesManager companyId="c" categories={[]} canManage />, dialog: "CategoryDialog", add: press("add"), fill: (d, v) => d.change("nameAr", v) },
    "price list": { manager: () => <PriceListsManager companyId="c" lists={[]} categories={[]} canManage />, dialog: "ListDialog", add: press("add"), fill: (d, v) => d.change("nameAr", v) },
    account: { manager: () => <ChartOfAccounts companyId="c" canManage accounts={[{ id: "g", code: "1", nameAr: "g", nameEn: null, isGroup: true, isActive: true, parentId: null, normalBalance: "debit", type: "asset" }] as never} />, dialog: "AddAccountDialog", add: press("add"),
      fill: (d, v) => { d.change("parent", "g", "value"); d.change("code", v); } },
    "voucher reason": { manager: () => <VoucherReasons companyId="c" reasons={[]} accounts={[]} canManage />, dialog: "ReasonDialog",
      add: (m) => (m.elements().find((e) => Array.isArray(e.props.children) && e.props.children[0] === "add")!.props.onClick as () => void)(), fill: (d, v) => d.change("nameAr", v) },
    warehouse: { manager: () => <WarehousesManager companyId="c" branches={[{ id: A, code: "A", nameAr: "أ", nameEn: null, isActive: true } as never]} warehouses={[]} canManage current={A} defaultBranch={A} />, dialog: "WarehouseDialog", add: press("add"),
      fill: (d, v) => { d.change("code", v); d.change("nameAr", "x"); } },
  };
  it.each(Object.entries(dialogs))("%s, its dialog closed and opened again", async (_name, c) => {
    const m = driveForm(c.manager());
    const open = () => driveForm(m.elements().find((e) => typeof e.type === "function" && e.type.name === c.dialog)!);
    c.add(m);
    const d = open();
    c.fill(d, "11");
    act.send.mockResolvedValue(undefined);
    await d.submit();
    const again = open();
    c.fill(again, "12");
    act.send.mockResolvedValue(made);
    await again.submit();
    expect(said(open())).toEqual([made]);
    const third = open();
    c.fill(third, "12");
    await third.submit();
    oneId(true);
  });

  it("a cash voucher, in its dialog: one request id, whatever is edited", async () => {
    const m = driveForm(<VouchersManager companyId="c" vouchers={[]} boxes={[{ ...box, accountId: "x", code: "1", isActive: true } as never]} place={place} accounts={[]} canPost initialOpen />);
    const d = driveForm(m.elements().find((e) => typeof e.type === "function" && e.type.name === "VoucherDialog")!);
    typed.set("amount", "5").set("counter", "k").set("date", "2026-12-22");
    act.send.mockResolvedValue(undefined);
    await d.submit();
    typed.set("reference", "TX");
    const conflict = { ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "posted", by: "changed", recorded: { id: "v", label: "RC-1", status: "posted" } } };
    act.send.mockResolvedValue(conflict);
    await d.submit();
    expect(ids()[1]).toBe(ids()[0]);
    expect(said(d)).toEqual([conflict]);
    await d.submit();
    expect(ids()[2]).not.toBe(ids()[0]);
  });

  it("an addition to a payslip, a leave type and a department, a plan and a payment method", async () => {
    const line = { id: "l1", employeeId: "e", employeeCode: "E1", fullName: "سارة", branchId: A, net: 0, paidAmount: 0, salaryBasic: 1, adjustments: 0, adjustmentRows: [], absences: 0, advances: 0 };
    const run = driveForm(<RunView companyId="c" run={{ id: "r", number: "PR-1", month: "2026-12-01", kind: "regular", status: "draft", branchId: null, exchangeRate: null, lines: [line] } as never} branchNames={{}} boxes={[]} place={place} can={{ prepare: true, post: true }} openCorrection={null} />);
    press("adjust")(run);
    const cases: [Driven, (v: string) => void, () => Promise<unknown>][] = [[run, (v) => { run.change("amount", "5"); run.change("reason", v); }, async () => { await run.submit(); await settle(); }]];
    for (const [button, label] of [["addLeave", "name"], ["addDepartment", "name"]] as const) {
      const f = driveForm(<HrSettingsForm companyId="c" settings={null} leaveTypes={[]} departments={[]} components={null} canPay />);
      press(button)(f);
      const dialog = () => f.elements().find((e) => e.props.title === (button === "addLeave" ? "leaveTitle" : "deptTitle"))!;
      cases.push([f, (v) => f.change(label, v), async () => { (dialog().props.onSubmit as (e: unknown) => void)({ preventDefault() {} }); await settle(); }]);
    }
    for (const [el, button, field] of [[<AdminPlans key="p" plans={[]} />, "newPlan", "code"], [<AdminMethods key="m" methods={[]} />, "newMethod", "nameAr"]] as const) {
      const f = driveForm(el);
      press(button)(f);
      cases.push([f, (v) => { typed.set(field, v); }, async () => { await f.submit(); await settle(); }]);
    }
    for (const [f, fill, submit] of cases) {
      act.send.mockReset();
      fill("n1");
      act.send.mockResolvedValue(undefined);
      await submit();
      fill("n2");
      act.send.mockResolvedValue(made);
      await submit();
      expect(said(f)).toEqual([made]);
      await submit();
      oneId(true);
    }
  });
});

describe("what is held, and for whom", () => {
  const made = other;
  const done = (data: unknown) => ({ ok: true, data, warnings: [] });
  const line = (id: string) => ({ id, employeeId: id, employeeCode: id, fullName: id, branchId: A, net: 0, paidAmount: 0, salaryBasic: 1, adjustments: 0, adjustmentRows: [] as { id: string; kind: string; amount: number; reason: string }[], absences: 0, advances: 0 });
  const run = (lines: object[]) => ({ companyId: "c", run: { id: "r", number: "PR-1", month: "2026-12-01", kind: "regular", status: "draft", branchId: null, exchangeRate: null, lines } as never, branchNames: {}, boxes: [], place, can: { prepare: true, post: true }, openCorrection: null });
  const adjust = (f: Driven, code: string) => (f.elements().find((e) => e.props["data-testid"] === `adjust-${code}`)!.props.onClick as () => void)();
  const add = async (f: Driven, amount: string, reason: string) => { f.change("amount", amount); f.change("reason", reason); await f.submit(); await settle(); };

  it.each([["customer", () => <HeldCustomer />, "علي"], ["supplier", () => <HeldSupplier />, "مورد"]] as const)("a %s added from a document, its dialog closed after a lost answer: what was sent is remembered, and what is named stays", async (_what, form, first) => {
    const held = driveForm(form());
    const d = dialogOf(held);
    d.change("name", first);
    act.send.mockResolvedValue(undefined);
    await d.submit();
    const again = dialogOf(held);
    again.change("name", first);
    act.send.mockResolvedValue(made());
    await again.submit();
    oneId();
    expect(act.added).not.toHaveBeenCalled();
    expect(said(dialogOf(held))).toEqual([made()]);
  });

  it("the sale's and the quote's «أضف عميلاً» keep it through a close", async () => {
    const f = driveForm(<QuoteForm companyId="c" branches={names} customers={[{ id: "c1", code: "1", name: "c1", isCash: true, currency: "SDG", priceListId: null }] as never} taxes={[]} priceLists={[]} usdRate={null} initialBranchId={A} today="2026-12-22" canManageCustomers canOverridePrice={false} /> as ReactElement);
    const open = () => { press("addCustomer")(f); return f.elements().find((e) => "onAdded" in e.props)!.props as never as Parameters<typeof CustomerQuickAdd>[0]; };
    const one = open();
    const d = driveForm(<CustomerQuickAdd {...one} />);
    d.change("name", "علي");
    act.send.mockResolvedValue(undefined);
    await d.submit();
    one.onClose();
    const e = driveForm(<CustomerQuickAdd {...open()} />);
    e.change("name", "علي");
    await e.submit();
    oneId();
  });

  it("a payslip: what one employee's addition left is not said to another; the additions shown are the run's as it was read last", async () => {
    const f = driveForm(<RunView {...run([line("l1"), line("l2")])} />);
    adjust(f, "l1");
    act.send.mockResolvedValue(undefined);
    await add(f, "5", "عيد");
    act.send.mockResolvedValue(made("عيد"));
    await add(f, "6", "عيد");
    expect(said(f)).toEqual([made("عيد")]);
    adjust(f, "l2");
    expect(said(f)).toEqual([]);
    adjust(f, "l1");
    expect(said(f)).toEqual([made("عيد")]);
    f.reprops(run([{ ...line("l1"), adjustmentRows: [{ id: "x", kind: "bonus", amount: 5, reason: "عيد" }] }, line("l2")]));
    expect(f.elements().some((e) => e.props.children === "عيد")).toBe(true);
  });
  it("a payslip: a recorded addition, then an equal one whose press never arrived: an id of its own, kept by the retry", async () => {
    const f = driveForm(<RunView {...run([{ ...line("l1"), adjustmentRows: [{ id: "old", kind: "bonus", amount: 1, reason: "عيد" }] }])} />);
    adjust(f, "l1");
    act.send.mockResolvedValue(done({ adjustment_id: "first" }));
    await add(f, "5", "عيد");
    adjust(f, "l1");
    act.send.mockResolvedValue(undefined);
    await add(f, "5", "عيد");
    await add(f, "5", "عيد");
    expect(ids()[1]).not.toBe(ids()[0]);
    expect(ids()[2]).toBe(ids()[1]);
  });
  it("a salary and a component, a leave type and a department: each says its own", async () => {
    const catalog = [{ id: "k1", nameAr: "k1", isActive: true, kind: "allowance", calc: "fixed", rate: 1 }, { id: "k2", nameAr: "k2", isActive: true, kind: "allowance", calc: "fixed", rate: 1 }];
    const f = driveForm(<PayPanel companyId="c" employeeId="e" hiredOn="2026-01-01" today="2026-12-22" salaries={[]} components={[]} catalog={catalog as never} canWrite />);
    press("addComponent")(f);
    act.send.mockResolvedValue(made());
    await f.submit(); await settle();
    expect(said(f)).toEqual([made()]);
    press("set")(f);
    expect(said(f)).toEqual([]);
    const h = driveForm(<HrSettingsForm companyId="c" settings={null} leaveTypes={[]} departments={[]} components={null} canPay />);
    press("addLeave")(h);
    h.change("name", "n");
    (h.elements().find((e) => e.props.title === "leaveTitle")!.props.onSubmit as (e: unknown) => void)({ preventDefault() {} }); await settle();
    expect(said(h)).toEqual([made()]);
    press("addDepartment")(h);
    expect(said(h)).toEqual([]);
  });
  it("a generated barcode is asked for by its own unit: the carton's press says nothing of the piece's", async () => {
    const unit = (id: string, factor: string) => ({ itemUnitId: `iu-${id}`, unitId: id, factor, isBase: factor === "1", barcodes: [] });
    const f = driveForm(<ItemForm companyId="c" detail={{ id: "i", code: "S", nameAr: "s", nameEn: null, categoryId: null, kind: "stock", baseUnitId: "p", priceCurrency: "SDG", taxId: null, trackBatches: false, isWeighed: false, scaleCode: null, expiryAlertDays: null, minStock: null, isActive: true,
      units: [unit("p", "1"), unit("k", "12")], prices: [], branchPrices: [] } as never} categories={[]} units={[{ id: "p", nameAr: "p", nameEn: null, isActive: true, allowsFractions: false }, { id: "k", nameAr: "k", nameEn: null, isActive: true, allowsFractions: false }] as never}
      priceLists={[]} taxes={[]} branches={[]} canManage canPrices costVisible={false} costLabels={{} as never} />);
    const generate = async (n: number) => { (f.elements().filter((e) => e.props["data-testid"] === "generate-barcode" || (Array.isArray(e.props.children) ? e.props.children.includes("generate") : e.props.children === "generate")).filter((e) => "onClick" in e.props)[n].props.onClick as () => void)(); await settle(); };
    act.send.mockResolvedValue(undefined);
    await generate(0);
    await generate(1);
    expect((act.send.mock.calls[1][0] as { itemUnitId: string }).itemUnitId).toBe("iu-k");
    expect(ids()[1]).not.toBe(ids()[0]);
    await generate(0);
    expect(ids()[2]).toBe(ids()[0]);
    act.send.mockResolvedValue(done("629100"));
    await generate(0);
    await generate(0);
    expect(ids()[3]).toBe(ids()[0]);
    expect(ids()[4]).not.toBe(ids()[0]);
    await generate(1);
    expect(ids()[5]).toBe(ids()[1]);
  });
  it("a payroll run: another month after a lost answer says the first, with its link", async () => {
    const f = driveForm(<RunCreate companyId="c" month="2026-12" branches={[]} />);
    act.send.mockResolvedValue(undefined);
    await f.submit();
    f.change("month", "2026-11");
    act.send.mockResolvedValue(made("PR-1", "found"));
    await f.submit();
    expect(sent()[1].earlier).toMatchObject({ names: ["2026-12"], same: false });
    expect(said(f)).toEqual([made("PR-1", "found")]);
    expect(act.push).not.toHaveBeenCalled();
  });
});

describe("a draft an earlier press left", () => {
  it("changed by a colleague: said, the invoice keeps its ids, and the next press carries the draft's id", async () => {
    const f = driveForm(documents["purchase invoice"].form());
    act.send.mockResolvedValue(undefined);
    await f.submit();
    const refused = { ok: false, code: "DUPLICATE", detail: { field: "draft", draftId: "d1", recorded: { id: "d1", label: null, status: "colleague" } } };
    act.send.mockResolvedValue(refused);
    await f.submit();
    expect(said(f)).toEqual([refused]);
    await f.submit();
    const s = sent() as { postRequestId?: string; invoice: { id?: string; requestId: string } }[];
    expect(s[1].invoice).not.toHaveProperty("id");
    expect(s[2]).toMatchObject({ postRequestId: s[0].postRequestId, invoice: { id: "d1", requestId: s[0].invoice.requestId } });
  });
  it.each(["purchase invoice", "expense", "journal"])("%s, posted by a colleague with this very content: the same document on every press, never a new one", async (what) => {
    const c = documents[what], f = driveForm(c.form());
    const press = type(f, c);
    act.send.mockResolvedValue(undefined);
    await press(f);
    const refused = { ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "posted", by: "same", draftId: "d1", recorded: { id: "d1", label: "N-7", status: "posted" } } };
    act.send.mockResolvedValue(refused);
    for (let n = 0; n < 3; n++) { await press(f); expect(said(f)).toEqual([refused]); }
    const s = act.send.mock.calls.map(([i]) => (i as { invoice?: { id?: string } }).invoice ?? (i as { id?: string }));
    expect(s.map((x) => x.id)).toEqual([undefined, undefined, "d1", "d1"]);
  });
  const theirs = { ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "posted", by: "same", draftId: "d1", recorded: { id: "d1", label: "N-7", status: "posted" } } };
  const startNew = (f: ReturnType<typeof driveForm>) => (f.elements().find((e) => e.type === RecordedBefore)!.props.onNew as () => void)();
  it.each(["purchase invoice", "expense", "journal"])("%s, posted by a colleague: «start a new document» clears the ids and the message, so the same content can be another document", async (what) => {
    const c = documents[what], f = driveForm(c.form());
    act.send.mockResolvedValue(theirs);
    await type(f, c)(f);
    startNew(f);
    // this one receives an order: its address is left, and the page keys the form on it
    if (what === "purchase invoice") return expect(act.replace).toHaveBeenCalledOnce();
    expect(said(f)).toEqual([]);
    await type(f, c)(f);
    const s = act.send.mock.calls.map(([i]) => (i as { invoice?: object }).invoice ?? i) as { id?: string; requestId?: string }[];
    expect(s[1].id).toBeUndefined();
    expect(s[1].requestId).toEqual(expect.any(String));
    expect(s[1].requestId).not.toBe(s[0].requestId);
  });
  it.each(["the button", "closing the dialog"])("voucher posted by a colleague, then %s: the type is free and the next is a voucher of its own", async (how) => {
    const m = driveForm(<VouchersManager companyId="c" vouchers={[]} boxes={[{ ...box, accountId: "x", code: "1", isActive: true } as never]} place={place} accounts={[]} canPost initialOpen />);
    const dialog = () => m.elements().find((e) => typeof e.type === "function" && e.type.name === "VoucherDialog")!;
    const first = dialog(), d = driveForm(first);
    typed.set("amount", "5").set("counter", "k").set("date", "2026-12-22");
    act.send.mockResolvedValue(theirs);
    await d.submit();
    expect(d.elements().find((e) => e.type === "fieldset")!.props.disabled).toBe(true);
    if (how === "the button") startNew(d);
    else (d.elements().find((e) => "onClose" in e.props)!.props.onClose as () => void)();
    // another key: React makes the dialog anew
    expect(dialog().key).not.toBe(first.key);
    expect(dialog().props.open).toBe(how === "the button");
  });
  it("of another voucher type: this one is recorded under a new id by the same press, the type is not locked, and the draft is said with its link", async () => {
    const m = driveForm(<VouchersManager companyId="c" vouchers={[]} boxes={[{ ...box, accountId: "x", code: "1", isActive: true } as never]} place={place} accounts={[]} canPost initialOpen />);
    const d = driveForm(m.elements().find((e) => typeof e.type === "function" && e.type.name === "VoucherDialog")!);
    typed.set("amount", "5").set("counter", "k").set("date", "2026-12-22");
    act.send.mockResolvedValue(undefined);
    await d.submit();
    (d.elements().find((e) => e.props.type === "radio" && e.props.checked === false)!.props.onChange as () => void)();
    act.send.mockResolvedValueOnce({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "type", code: "immutable" }], left: "D" } }).mockResolvedValueOnce({ ok: false, code: "PERIOD_CLOSED" }).mockResolvedValue({ ok: true, data: { number: "PV-1" }, warnings: [] });
    await d.submit();
    expect(ids()[1]).toBe(ids()[0]);
    expect(ids()[2]).not.toBe(ids()[0]);
    expect(act.send.mock.calls[2][0]).toMatchObject({ type: "payment", id: undefined });
    expect(d.elements().find((e) => e.type === "fieldset")!.props.disabled).toBe(false);
    await d.submit();
    expect(m.elements().map((e) => (e.props.action as { props?: { href?: string } } | undefined)?.props?.href)).toContain("#voucher-D");
  });
});

// R42: the list on the page follows the shell's branch, the form's box may be another branch's
describe("saved in another branch than the one the list shows: the success says where it is", () => {
  const Z = "zz", boxes = [{ ...box, accountId: "x", code: "1", isActive: true }, { ...box, id: "boxZ", branchId: Z, accountId: "y", code: "2", isActive: true }] as never;
  const names = documentPlace([{ id: A, code: "A", nameAr: "A", isActive: true, createdAt: "2026-12-01" }, { id: Z, code: "Z", nameAr: "ز", isActive: true, createdAt: "2026-12-02" }], null, "ar");
  const scope = (branchId: string) => ({ branchId, nameAr: branchId, nameEn: null, every: "company" as const, allHref: "/c/accounting/vouchers" });
  const said = (f: ReturnType<typeof driveForm>) => { f.elements(); return act.said.splice(0).filter((x) => (x as unknown[])[0] === "elsewhere"); };
  it.each([["the list's own", A, []], ["another", Z, [["elsewhere", { branch: "A" }]]]] as const)("an expense paid from a box of %s branch", async (_w, listBranch, told) => {
    const f = driveForm(<ExpenseForm companyId="c" listBranch={listBranch} boxes={boxes} place={names} kinds={[{ id: "k", code: "5221", nameAr: "إيجار", nameEn: null }] as never} />);
    typed.set("amount", "5").set("kind", "k").set("box", "box");
    act.send.mockResolvedValue({ ok: true, data: { number: "EXP-1" }, warnings: [] });
    act.said.length = 0;
    await f.submit();
    expect(said(f)).toEqual(told);
  });
  it("a voucher: told of the box's branch; a transfer INTO the list's branch is in the list, so nothing is said", async () => {
    const run = async (transfer: boolean) => {
      const m = driveForm(<VouchersManager companyId="c" vouchers={[]} boxes={boxes} place={names} accounts={[]} canPost initialOpen scope={scope(Z)} />);
      const d = driveForm(m.elements().find((e) => typeof e.type === "function" && e.type.name === "VoucherDialog")!);
      typed.set("amount", "5").set("counter", "k").set("date", "2026-12-22");
      if (transfer) {
        (d.elements().filter((e) => e.props.type === "radio").at(-1)!.props.onChange as () => void)();
        d.change("toBox", "boxZ", "value");
      }
      act.send.mockResolvedValue({ ok: true, data: { number: "V-1" }, warnings: [] });
      act.said.length = 0;
      await d.submit();
      return m;
    };
    expect(said(await run(false))).toEqual([["elsewhere", { branch: "A" }]]);
    expect(said(await run(true))).toEqual([]);
  });
  it("a draft the lost press left, not in the narrowed list: its link opens the list of every branch", async () => {
    const m = driveForm(<VouchersManager companyId="c" vouchers={[]} boxes={boxes} place={names} accounts={[]} canPost initialOpen scope={scope(Z)} />);
    const d = driveForm(m.elements().find((e) => typeof e.type === "function" && e.type.name === "VoucherDialog")!);
    typed.set("amount", "5").set("counter", "k").set("date", "2026-12-22");
    act.send.mockResolvedValueOnce({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "type", code: "immutable" }], left: "D" } }).mockResolvedValue({ ok: true, data: { number: "V-1" }, warnings: [] });
    await d.submit();
    expect(m.elements().map((e) => (e.props.action as { props?: { href?: string } } | undefined)?.props?.href)).toContain("/c/accounting/vouchers#voucher-D");
  });
});

describe("the version of a draft goes with every save onto it, so a colleague's change is never replaced unseen", () => {
  const drafts = () => act.send.mock.calls.map(([i]) => { const x = ((i as { invoice?: object }).invoice ?? i) as { id?: string; version?: string }; return [x.id, x.version]; });
  const refusedWith = (code: string, more: object = {}) => ({ ok: false, code, detail: { draftId: "d1", ...more } });
  const colleague = (version: string) => refusedWith("DUPLICATE", { field: "draft", version, recorded: { id: "d1", label: null, status: "colleague" } });
  const voucher = () => {
    const m = driveForm(<VouchersManager companyId="c" vouchers={[]} boxes={[{ ...box, accountId: "x", code: "1", isActive: true } as never]} place={place} accounts={[]} canPost initialOpen />);
    typed.set("amount", "5").set("counter", "k").set("date", "2026-12-22");
    const d = driveForm(m.elements().find((e) => typeof e.type === "function" && e.type.name === "VoucherDialog")!);
    return [d, () => d.submit()] as const;
  };
  it.each(["purchase invoice", "expense", "journal", "voucher"])("%s: the version its first save made, kept through a refusal that says none, then the colleague's once he was named", async (what) => {
    const c = documents[what];
    const f = what === "voucher" ? null : driveForm(c.form());
    // the journal keeps a draft its post left; its «save» goes by the request id until it is on the entry's own page
    const [d, go] = f ? [f, () => { c.type(f); return (what === "journal" ? click("post") : type(f, c))(f); }] as const : voucher();
    act.send.mockResolvedValue(refusedWith("PERIOD_CLOSED", { version: "v1" }));
    await go();
    act.send.mockResolvedValue({ ok: false, code: "PERIOD_CLOSED" });
    await go();
    act.send.mockResolvedValue(colleague("v-his"));
    await go();
    expect(said(d)).toHaveLength(1);
    act.send.mockResolvedValue(colleague("v-hers"));
    await go(); // changed once more before this press: said again
    expect(said(d)).toHaveLength(1);
    await go();
    expect(drafts()).toEqual([[undefined, undefined], ["d1", "v1"], ["d1", "v1"], ["d1", "v-his"], ["d1", "v-hers"]]);
  });
  it("a journal entry opened from its page: the version it was opened with; «show the change» gives the page as it is now", async () => {
    const base = documents.journal.form().props as Parameters<typeof JournalEditor>[0];
    const initial = { id: "J", status: "draft", entryDate: "2026-12-22", branchId: A, description: "x", updatedAt: "v0", lines: [] } as never;
    const page = driveForm(<JournalEditor {...base} initial={initial} />);
    act.send.mockResolvedValue({ ok: false, code: "DUPLICATE", detail: { field: "draft", draftId: "J", version: "v9", recorded: { id: "J", label: null, status: "colleague" } } });
    await click("saveDraft")(page);
    expect(drafts()).toEqual([["J", "v0"]]);
    expect(act.refresh).toHaveBeenCalled();
    page.reprops({ initial: { ...(initial as object), description: "ما كتبه الزميل", updatedAt: "v9" } });
    expect(page.value("description")).toBe("x");
    const use = page.elements().find((e) => e.type === RecordedBefore)!.props.use as ReactElement<{ children: string; onClick: () => void }>;
    expect(use.props.children).toBe("recorded.theirs");
    use.props.onClick();
    expect(page.value("description")).toBe("ما كتبه الزميل");
    expect(said(page)).toEqual([]);
  });
});

describe("a page older than the program", () => {
  it("a purchase says reload and check the list before entering it again, never «press again»", async () => {
    const f = driveForm(documents["purchase invoice"].form());
    const text = () => f.elements().find((e) => e.props.testId === "purchase-error")!.props.error;
    act.send.mockRejectedValueOnce(new Error("offline"));
    await f.submit();
    expect(text()).toBe("network checkList");
    act.send.mockRejectedValueOnce(new Error('Server Action "x" was not found on the server.'));
    await f.submit();
    expect(text()).toBe("staleVersion checkListStale");
  });
});

describe("the journal form and the reversal", () => {
  it("a colleague's draft was said; what the next press is refused for is shown, not hidden behind it", async () => {
    const f = driveForm(documents.journal.form());
    f.change("description", "إيجار");
    act.send.mockResolvedValue(undefined);
    await click("saveDraft")(f);
    act.send.mockResolvedValue({ ok: false, code: "DUPLICATE", detail: { field: "draft", draftId: "D", recorded: { id: "D", label: null, status: "colleague" } } });
    await click("saveDraft")(f);
    expect(said(f)).toHaveLength(1);
    act.send.mockResolvedValue({ ok: false, code: "PERIOD_CLOSED" });
    await click("saveDraft")(f);
    expect(act.send.mock.lastCall![0]).toMatchObject({ id: "D" });
    expect(said(f)).toEqual([]);
    expect(f.elements().filter((e) => e.type === ErrorAlert && e.props.error)).toHaveLength(1);
  });
  it("«اعكس القيد» opens its dialog, which is loaded apart, sends the reason and closes", async () => {
    const page = driveForm(<ReverseJournal companyId="c" entryId="e" />);
    const part = () => page.elements().find((e) => "onClose" in e.props);
    expect(part()).toBeUndefined();
    press("reverse")(page);
    const loader = driveForm(part()!, { effects: true });
    loader.elements();
    await vi.waitFor(() => expect(loader.elements()).toHaveLength(1));
    const dialog = driveForm(loader.elements()[0]);
    typed.set("reason", "خطأ");
    act.send.mockResolvedValue({ ok: true, data: {}, warnings: [] });
    await dialog.submit(); await settle();
    expect(act.send.mock.lastCall![0]).toEqual({ companyId: "c", entryId: "e", reason: "خطأ" });
    expect(part()).toBeUndefined();
  });
});

describe("what the message says", () => {
  const Said = (answer: object, props: object = {}) => {
    const el = driveForm(<RecordedBefore answer={answer as never} {...props} />).elements()[0];
    const all = driveForm(el).elements();
    return { key: all.find((e) => e.props["data-testid"] === "recorded-before")!.props.children, href: (all[0].props.action as { props: { href: string } } | undefined)?.props.href };
  };
  const was = (status: string, label: string | null = null, more: object = {}) => ({ ok: false, code: "DUPLICATE", detail: { recorded: { id: "d", label, status }, ...more } });
  it("the status before the number: a cancelled draft has none, and is not «recorded»", () => {
    expect(Said(was("cancelled")).key).toBe("cancelled");
    expect(Said(was("undone")).key).toBe("cancelled");
    expect(Said(was("rejected")).key).toBe("rejected");
    expect(Said(was("posted")).key).toBe("unknown");
    expect(Said(was("posted", "N-1")).key).toBe("posted");
    expect(Said(was("posted", "N-1", { by: "other" })).key).toBe("other");
    expect(Said(was("posted", "N-1", { by: "same" })).key).toBe("same");
    expect(Said(was("posted", "N-1", { by: "changed" })).key).toBe("posted");
    // an order or a transfer already sent is a document like any other, not a subscription request
    expect(Said(was("sent", "PO-1")).key).toBe("posted");
    for (const s of ["applied", "requested", "made", "found", "taken", "replaces", "colleague"]) expect(Said(was(s, "n")).key).toBe(s);
  });
  it("only a colleague's same document offers a new one", () => {
    const labels = (answer: object) => { const el = driveForm(<RecordedBefore answer={answer as never} open={() => "/c/doc"} onNew={() => {}} />).elements()[0];
      const action = driveForm(el).elements()[0].props.action as ReactElement<{ children?: unknown }>; return JSON.stringify(action.props.children); };
    expect(labels(was("posted", "N-1", { by: "same" }))).toContain("startNew");
    for (const x of [was("posted", "N-1"), was("posted", "N-1", { by: "other" }), was("cancelled", "N-1")]) expect(labels(x)).not.toContain("startNew");
  });
  it("a hidden document gives the list, not a page he may not open; the expense gives the list under its form", () => {
    expect(Said(was("hidden"), { list: "/c/list", open: () => "/c/doc" })).toEqual({ key: "unknown", href: "/c/list" });
    const f = driveForm(documents.expense.form());
    expect(f.elements().find((e) => e.type === RecordedBefore)!.props.list).toBe("#recent-expenses");
  });
  it("a transfer whose content changed after a lost answer names the one saved, and a cancelled one says so", async () => {
    const f = driveForm(<TransferEditor companyId="c" today="2026-12-22" warehouses={[{ ...warehouses[0], nameAr: "w", nameEn: null }] as never} destinations={[]} fractions={{}} branchNames={{}} canSave
      initial={{ sourceWarehouseId: "w", destWarehouseId: "v", staged: false, note: "", docDate: "2026-12-22", lines: [{ key: "1", itemId: "i", itemLabel: "سكر", unitId: "u", qty: "1", batchId: null, note: "" }] as never }} /> as ReactElement);
    act.said.length = 0;
    act.send.mockResolvedValue({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "request_id", code: "conflict" }], recorded: { id: "t", label: "TR-7", status: "draft" } } });
    await f.submit();
    expect(act.said).toContainEqual(["requestConflict", { label: "TR-7" }]);
    act.send.mockResolvedValue({ ok: false, code: "DUPLICATE", detail: { field: "request_id", recorded: { id: "t", label: "TR-7", status: "cancelled" } } });
    await f.submit();
    expect(act.said).toContainEqual(["recorded.cancelled", { label: "TR-7" }]);
    expect(ids()[1]).not.toBe(ids()[0]);
  });
});

describe("two more that the server answers by comparing", () => {
  it("an extension carries the end the admin saw; one already made is said and stays, and the page is read again once the dialog is closed", async () => {
    typed.set("months", "3");
    const f = driveForm(<AdminCompanies companies={[{ id: "co", name: "n", status: "active", planCode: "basic", trialEndsAt: null, subscriptionEndsAt: "2027-01-01", maxBranches: 1, maxTerminals: 1, maxUsers: 1 }, { id: "co2", name: "m", status: "active", planCode: "basic", trialEndsAt: null, subscriptionEndsAt: "2027-01-01", maxBranches: 1, maxTerminals: 1, maxUsers: 1 }] as never} plans={[]} credits={[]} now={Date.parse("2026-12-28")} /> as ReactElement);
    (f.elements().find((e) => e.props.children === "extend" && "onClick" in e.props)!.props.onClick as () => void)();
    const earlier = { ok: false, code: "DUPLICATE", detail: { field: "ends_at", recorded: { id: "co", label: "2027-04-01", status: "extended" } } };
    act.send.mockResolvedValue(earlier);
    await f.submit();
    expect(act.send.mock.calls[0][0]).toMatchObject({ companyId: "co", months: 3, endsAt: "2027-01-01" });
    expect(said(f)).toEqual([earlier]);
    // not under the dialog: a read that failed would take it, and the refusal, away (PR #81, N1)
    expect(act.refresh).not.toHaveBeenCalled();
    (f.elements().find((e) => e.props.open === true)!.props.onClose as () => void)();
    expect(act.refresh).toHaveBeenCalledTimes(1);
    // another company's form does not say it
    (f.elements().filter((e) => e.props.children === "extend" && "onClick" in e.props)[1].props.onClick as () => void)();
    expect(said(f)).toEqual([]);
  });

  // PR #81, H1: whatever was pressed, a page read again without the company (or the request) leaves the dialog as it stands
  const NOW = Date.parse("2026-12-28T09:00:00Z");
  const co = { id: "co", name: "n", status: "active", state: "active", planCode: "basic", trialEndsAt: null, subscriptionEndsAt: "2027-01-01T09:00:00Z", endsAt: "2027-01-01T09:00:00Z", daysLeft: 4, ended: false, maxBranches: 1, maxTerminals: 1, maxUsers: 1 };
  const dialog = (f: Driven) => f.elements().find((e) => e.props.open === true && typeof e.props.title === "string")?.props.title;
  const ends = (f: Driven) => f.elements().find((e) => e.props.label === "months")?.props.hint;
  const plans = [{ code: "basic", name: "b", maxBranches: 1, maxTerminals: 1, maxUsers: 1 }];
  const menu = (key: string) => (f: Driven) => (f.elements().flatMap((e) => (e.props.items ?? []) as { key: string; onSelect?: () => void }[]).find((x) => x.key === key && x.onSelect)!.onSelect!)();

  it.each([["activate", menu("activate")], ["extend", press("extend")], ["suspend", menu("suspend")], ["pins", menu("pins")]] as const)("the %s dialog outlives its company's place on the list", (kind, open) => {
    const f = driveForm(<AdminCompanies companies={[co] as never} plans={plans} credits={[]} now={NOW} empty="none" /> as ReactElement);
    open(f);
    expect(dialog(f)).toBe(`${kind}: n`);
    f.reprops({ companies: [] });
    expect(dialog(f)).toBe(`${kind}: n`);
  });

  it.each(["approve", "reject"])("the %s dialog outlives its request's card, answered or not", async (kind) => {
    const r = { id: "r", number: "SR-1", status: "pending", period: "month", currency: "USD", total: 1, amountPaid: 1, creditBalance: 0, quote: null, approvedQuote: null, quoteNow: null, createdAt: "2026-12-01", companyName: "n", planName: "b" };
    const f = driveForm(<AdminRequests items={[r] as never} empty="none" /> as ReactElement);
    press(`admin.${kind}`)(f);
    await f.submit(); // the answer is lost
    f.reprops({ items: [] });
    expect(dialog(f)).toBe(`admin.${kind}: SR-1`);
    expect(act.refresh).not.toHaveBeenCalled();
    (f.elements().find((e) => e.props.open === true)!.props.onClose as () => void)();
    expect(dialog(f)).toBeUndefined();
    expect(act.refresh).toHaveBeenCalledTimes(1); // it may have been done: the page is read once he closes it
  });

  it.each(["approve", "reject"] as const)("a refused %s is not read again under its dialog, but once it is closed", async (kind) => {
    const billing = await import("@/features/billing/actions");
    vi.mocked(kind === "approve" ? billing.approveSubscriptionRequestAction : billing.rejectSubscriptionRequestAction).mockResolvedValueOnce({ ok: false, code: "VALIDATION_FAILED" } as never);
    const r = { id: "r", number: "SR-1", status: "pending", period: "month", currency: "USD", total: 1, amountPaid: 1, creditBalance: 0, quote: null, approvedQuote: null, quoteNow: null, createdAt: "2026-12-01", companyName: "n", planName: "b" };
    const f = driveForm(<AdminRequests items={[r] as never} empty="none" /> as ReactElement);
    press(`admin.${kind}`)(f);
    await f.submit();
    expect(dialog(f)).toBe(`admin.${kind}: SR-1`);
    expect(act.refresh).not.toHaveBeenCalled();
    act.said.splice(0);
    (f.elements().find((e) => e.props.open === true)!.props.onClose as () => void)();
    expect(act.refresh).toHaveBeenCalledTimes(1);
    expect(dialog(f)).toBeUndefined();
  });

  it("M1: after a lost answer the dialog keeps the end it was pressed with, the repeat is the same request, and the note says the server's end", async () => {
    typed.set("months", "1");
    const f = driveForm(<AdminEnding companies={[co] as never} plans={plans} credits={[]} now={NOW} empty="none" /> as ReactElement);
    press("extend")(f);
    const end = () => { act.said.splice(0); ends(f); return act.said.find((x) => (x as unknown[])[0] === "endsAfter"); };
    expect(end()).toEqual(["endsAfter", { date: "01/02/2027" }]);
    act.send.mockResolvedValue(undefined);
    await f.submit();
    expect(act.refresh).not.toHaveBeenCalled();
    f.reprops({ companies: [{ ...co, subscriptionEndsAt: "2027-02-01T09:00:00Z", endsAt: "2027-02-01T09:00:00Z" }] });
    expect(end()).toEqual(["endsAfter", { date: "01/02/2027" }]);
    act.said.splice(0);
    act.send.mockResolvedValue({ ok: true, data: { replayed: true, subscription_ends_at: "2027-02-01T09:00:00Z" }, warnings: [] });
    await f.submit();
    expect(sent()[1]).toEqual(sent()[0]);
    expect(act.said).toContainEqual(["extendedTo", { date: "01/02/2027" }]);
    expect(dialog(f)).toBeUndefined();
  });

  it("a refused extension whose company left the list goes on from the end the refusal named", async () => {
    typed.set("months", "1");
    const f = driveForm(<AdminEnding companies={[co] as never} plans={plans} credits={[]} now={NOW} empty="none" /> as ReactElement);
    press("extend")(f);
    const earlier = { ok: false, code: "DUPLICATE", detail: { field: "ends_at", endsAt: "2027-04-01T09:00:00Z", recorded: { id: "co", label: "2027-04-01", status: "extended" } } };
    act.send.mockResolvedValue(earlier);
    await f.submit();
    f.reprops({ companies: [] });
    expect(said(f)).toEqual([earlier]);
    await f.submit();
    expect(sent()[1]).toMatchObject({ endsAt: "2027-04-01T09:00:00Z" });
    expect(ids()[1]).not.toBe(ids()[0]);
  });

  it("a new company keeps one id for the visit, and an earlier one is named instead of being opened as this one", async () => {
    typed.set("name", "بقالة").set("branchName", "الرئيسي").set("activityType", "supermarket");
    const f = driveForm(<OnboardingWizard />);
    (f.elements().find((e) => e.type === "form")!.props.ref as { current: unknown }).current = { reportValidity: () => true };
    press("next")(f);
    act.send.mockResolvedValue(undefined);
    await f.submit();
    typed.set("name", "بقالة النور");
    const earlier = { ok: false, code: "DUPLICATE", detail: { field: "request_id", recorded: { id: "co", label: "بقالة", status: "company" } } };
    act.send.mockResolvedValue(earlier);
    await f.submit();
    expect(ids()[0]).toMatch(/^[0-9a-f-]{36}$/);
    expect(ids()[1]).toBe(ids()[0]);
    expect(said(f)).toEqual([earlier]);
  });
});

describe("where a request id is made", () => {
  it("only these files of src make a random id, each this many times: another one, or one more, is looked at here first", async () => {
    const { readdirSync, readFileSync } = await import("node:fs");
    const code = (path: string) => readFileSync(path, "utf8").replace(/\/\*[\s\S]*?\*\/|(^|[^:])\/\/.*$/gm, "$1");
    const found: Record<string, number> = {};
    for (const x of readdirSync("src", { recursive: true }) as string[]) {
      if (!/\.tsx?$/.test(x) || /__tests__|\.test\./.test(x)) continue;
      const n = code(`src/${x}`).match(/randomUUID|getRandomValues/g)?.length ?? 0;
      if (n) found[x] = n;
    }
    expect(found).toEqual({
      "features/accounting/components/opening-import.ts": 1, // the import's own id, kept across its batches
      "features/attachments/components/AttachmentsPanel.tsx": 1, // one id per chosen file: it names the file, so sending it again adds nothing twice
      "features/billing/repository.ts": 1, "features/inventory/repository.ts": 1, "features/platform/repository.ts": 1, "features/sales/repository.ts": 1, // the name of an uploaded file
      "features/inventory/components/stock/CountSheet.tsx": 1, // per counted lines: a count is set, not added, so a second save cannot double it
      "features/inventory/components/stock/doc-client.tsx": 1, // useIntentKey: one id per stock document
      "features/platform/components/OnboardingWizard.tsx": 1, // one id per visit
      "features/platform/components/PosEntry.tsx": 1, // the device
      "features/purchases/components/PurchaseInvoiceForm.tsx": 1, // the post's own id, one per invoice on the screen
      "features/sales/components/SaleForm.tsx": 2, // the sale on this screen, and its one request id
      "features/sales/components/sale-stash.ts": 1, // the same sale, kept through a reload
      "lib/hooks/useCreateOnce.ts": 1, // one id per record of a form that is no document, of each scope
      "lib/hooks/useRequestId.ts": 1, // one id per document on the screen
      "pos/ids.ts": 1, "pos/local-repository.ts": 2, // the till's own document ids, and the mark of its item list
    });
  });
});
