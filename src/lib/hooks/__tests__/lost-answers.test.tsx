import { beforeEach, describe, expect, it, vi } from "vitest";
import type { ReactElement } from "react";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { documentPlace } from "@/lib/branch/document-default";
import { driveForm } from "@/lib/__tests__/form-driver";

// Every form that creates a record, pressed with a lost answer, edited and pressed again (idempotency PR, audit.md): the second press must
// carry what lets the server find the first (one request id, or the names already sent), a refusal that names the earlier record must stay
// on the screen through further edits, and only the press after it is a new record.
const act = vi.hoisted(() => { const send = vi.fn(); return { send, refresh: vi.fn(), last: undefined as unknown }; });
const all = vi.hoisted(() => (names: string[]) => Object.fromEntries(names.map((n) => [n, act.send])));
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string) => k, { has: () => true, raw: (k: string) => k }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useSearchParams: () => new URLSearchParams(), useRouter: () => ({ refresh: act.refresh, push() {}, replace() {} }) }));
vi.mock("@/lib/hooks/useActionForm", () => ({ useActionForm: (f: (i: unknown) => unknown) => ({ submit: async (i: unknown) => (act.last = await f(i)), pending: false, fields: {}, error: null, requestFailed: false, refusal: null, result: act.last }) }));
vi.mock("@/features/sales/actions", () => ({ ...all(["postReceiptAction", "postReturnAction", "setCustomerOpeningAction", "saveCustomerAction"]), customerDebtsAction: async () => null, undoCustomerOpeningAction: vi.fn(), deactivateCustomerAction: vi.fn() }));
vi.mock("@/features/sales/quote-actions", () => ({ saveQuoteAction: (_c: string, i: unknown) => act.send(i) }));
vi.mock("@/features/purchases/actions", () => ({ ...all(["confirmPurchaseAction", "savePurchaseDraftAction", "postPurchaseReturnAction", "postSupplierPaymentAction", "setSupplierOpeningAction", "saveOrderAction", "saveSupplierAction"]),
  itemFlagsAction: vi.fn(), orderLinesAction: vi.fn(), itemBatchesAction: vi.fn(), supplierDebtsAction: async () => null, undoSupplierOpeningAction: vi.fn(), findSupplierAction: async () => null, ...all(["applyPartyImportAction"]), validatePartyImportAction: async () => ({ ok: true, data: { valid: true, errors: [], rows: 1, openings: 0, warnings: [] } }), deactivateSupplierAction: vi.fn() }));
vi.mock("@/features/hr/actions", () => ({ ...all(["createAdvanceAction", "saveEmployeeAction", "setSalaryAction", "setComponentAction", "saveLeaveTypeAction", "saveDepartmentAction", "adjustLineAction", "applyEmployeesImportAction"]),
  validateEmployeesImportAction: async () => ({ ok: true, data: { valid: true, errors: [] } }), importAttendanceAction: vi.fn(), savePayComponentAction: vi.fn(), saveHrSettingsAction: vi.fn(),
  recalculateRunAction: vi.fn(), approveRunAction: vi.fn(), cancelRunAction: vi.fn(), correctRunAction: vi.fn(), payRunAction: vi.fn(), payslipTokenAction: vi.fn() }));
vi.mock("@/features/accounting/actions", () => ({ ...all(["postExpenseAction", "postVoucherAction", "saveJournalAction", "postJournalAction", "upsertTaxAction", "upsertCashAccountAction", "createAccountAction"]), cancelVoucherAction: vi.fn(), renameAccountAction: vi.fn(), deactivateAccountAction: vi.fn() }));
vi.mock("@/features/inventory/actions", () => ({ ...all(["applyOpeningAction", "saveUnitAction", "saveCategoryAction", "savePriceListAction", "saveVoucherReasonAction", "saveItemAction", "importItemsAction"]),
  generateBarcodeAction: vi.fn(), setBranchPriceAction: vi.fn(), validateImportAction: async () => ({ ok: true, data: { valid: true, errors: [], rows: 1 } }), validateOpeningAction: async () => ({ ok: true, data: { valid: true, errors: [], rows: 1, items: 1 } }), bulkPriceAction: vi.fn() }));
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
import { TaxesManager } from "@/features/accounting/components/TaxesManager";
import { VouchersManager } from "@/features/accounting/components/VouchersManager";
import { AdminMethods, AdminPlans } from "@/features/billing/components/AdminBilling";
import { SubscriptionPanel } from "@/features/billing/components/SubscriptionPanel";
import { AdvanceForm } from "@/features/hr/components/AdvanceForm";
import { EmployeeForm } from "@/features/hr/components/EmployeeForm";
import { HrImport } from "@/features/hr/components/HrImport";
import { HrSettingsForm } from "@/features/hr/components/HrSettingsForm";
import { PayPanel } from "@/features/hr/components/PayPanel";
import { RunView } from "@/features/hr/components/RunView";
import { CategoriesManager } from "@/features/inventory/components/CategoriesManager";
import { ItemForm } from "@/features/inventory/components/ItemForm";
import { ItemsImport } from "@/features/inventory/components/ItemsImport";
import { PriceListsManager } from "@/features/inventory/components/PriceListsManager";
import { UnitsManager } from "@/features/inventory/components/UnitsManager";
import { VoucherReasons } from "@/features/inventory/components/settings/VoucherReasons";
import { OpeningEntry } from "@/features/inventory/components/stock/OpeningEntry";
import { AdminCompanies } from "@/features/platform/components/AdminCompanies";
import { BranchesManager } from "@/features/platform/components/BranchesManager";
import { MembersManager } from "@/features/platform/components/MembersManager";
import { OnboardingWizard } from "@/features/platform/components/OnboardingWizard";
import { WarehousesManager } from "@/features/platform/components/WarehousesManager";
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
beforeEach(() => { vi.clearAllMocks(); typed.clear(); act.last = undefined; });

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

const creates: Record<string, Case & { first: string }> = {
  customer: { form: () => <CustomerForm companyId="c" customer={null} branches={names} priceLists={[]} canManage memberAllBranches back={null} focus={null} />, first: "علي", type: set("name", "علي"), edit: set("name", "علي أحمد") },
  "customer from the sale": { form: () => <CustomerQuickAdd companyId="c" open onClose={() => {}} onAdded={() => {}} defaultType="individual" /> as ReactElement, first: "علي", type: set("name", "علي"), edit: set("name", "علي أحمد") },
  supplier: { form: () => <SupplierForm companyId="c" supplier={null} canManage /> as ReactElement, first: "مورد", type: set("name", "مورد"), edit: set("name", "مورد 2") },
  "supplier from the invoice": { form: () => <SupplierQuickAdd companyId="c" open onClose={() => {}} onAdded={() => {}} />, first: "مورد", type: set("name", "مورد"), edit: set("name", "مورد 2") },
  employee: { form: () => <EmployeeForm companyId="c" employee={null} branches={[{ value: A, label: "أ" }]} departments={[]} members={[]} defaultBranchId={A} today="2026-12-22" canManage /> as ReactElement, first: "سارة", type: set("name", "سارة"), edit: set("name", "سارة علي") },
  tax: { form: () => <TaxesManager companyId="c" taxes={[]} accounts={[]} canManage /> as ReactElement, first: "ضريبة", type: () => { typed.set("name", "ضريبة"); }, edit: () => { typed.set("name", "ضريبة 2"); } },
  salary: { form: () => <PayPanel companyId="c" employeeId="e" hiredOn="2026-01-01" today="2026-12-22" salaries={[]} components={[]} catalog={[]} canWrite />, first: "2026-01-01",
    type: (f) => { void click("set")(f); f.change("basic", "1000"); }, edit: set("from", "2026-02-01", "value") },
};

describe("a create whose RPC takes no request id: after a lost answer the press says what was sent, and the server's «already made» stays on the screen", () => {
  it.each(Object.entries(creates))("%s", async (_name, c) => {
    const f = driveForm(c.form());
    const press = type(f, c);
    act.send.mockResolvedValue(undefined);
    await press(f);
    expect(sent()[0].earlier).toBeUndefined();
    c.edit(f);
    const made = { ok: false, code: "DUPLICATE", detail: { field: "earlier", recorded: { id: "x", label: c.first, status: "made" } } };
    act.send.mockResolvedValue(made);
    await press(f);
    expect(sent()[1].earlier).toMatchObject({ names: [c.first] });
    expect(said(f)).toEqual([made]);
    await press(f);
    expect(sent()[2].earlier).toBeUndefined();
  });
});

/** The settings screens that add from their own form: the same, whatever their fields are called. */
const settings: Record<string, Case & { first: string }> = {
  branch: { form: () => <BranchesManager companyId="c" branches={[]} />, first: "B1", type: () => { typed.set("code", "B1").set("nameAr", "x"); }, edit: () => { typed.set("code", "B2"); } },
  "cash box": { form: () => <CashAccountsManager companyId="c" boxes={[]} branches={[]} canManage defaultBranchId={A} />, first: "خزينة", type: () => { typed.set("name", "خزينة").set("kind", "cash").set("branch", A).set("currency", "SDG"); }, edit: () => { typed.set("name", "خزينة 2"); } },
  "member invite": { form: () => <MembersManager companyId="c" companyName="c" currentUserId="u" members={[]} branches={[]} />, first: "a@example.com", type: () => { typed.set("email", "A@example.com").set("role", "cashier"); }, edit: () => { typed.set("email", "b@example.com"); } },
  item: { form: () => <ItemForm companyId="c" detail={null} categories={[]} units={[{ id: "u", nameAr: "u", nameEn: null, isActive: true, allowsFractions: false }] as never} priceLists={[]} taxes={[]} branches={[]} canManage canPrices costVisible={false} costLabels={{} as never} justSaved={false} />,
    first: "S1", type: set("code", "S1"), edit: set("code", "S2") },
};
describe("a setting or an item is added once too", () => {
  const made = { ok: false, code: "DUPLICATE", detail: { field: "earlier", recorded: { id: "x", label: "n", status: "made" } } };
  it.each(Object.entries(settings))("%s", async (_name, c) => {
    const f = driveForm(c.form());
    const press = type(f, c);
    // the form whose dialog is opened first
    act.send.mockResolvedValue(undefined);
    if (_name === "cash box") await click("add")(f);
    await press(f);
    c.edit(f);
    act.send.mockResolvedValue(made);
    await press(f);
    expect(sent()[1].earlier).toMatchObject({ names: [c.first] });
    expect(said(f)).toEqual([made]);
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
    expect(sent()[0].earlier).toBeUndefined();
    const again = open();
    c.fill(again, "12");
    act.send.mockResolvedValue(made);
    await again.submit();
    expect(sent()[1].earlier).toMatchObject({ names: ["11"] });
    expect(said(open())).toEqual([made]);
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
      expect(sent().map((x) => x.earlier?.names)).toEqual([undefined, ["n1"]]);
      expect(said(f)).toEqual([made]);
    }
  });
});

describe("two more that the server answers by comparing", () => {
  it("an extension carries the end the admin saw; one already made is said, the page is read again, and the message stays", async () => {
    typed.set("months", "3");
    const f = driveForm(<AdminCompanies companies={[{ id: "co", name: "n", status: "active", planCode: "basic", trialEndsAt: null, subscriptionEndsAt: "2027-01-01", maxBranches: 1, maxTerminals: 1, maxUsers: 1 }] as never} plans={[]} credits={[]} /> as ReactElement);
    (f.elements().find((e) => e.props.children === "extend" && "onClick" in e.props)!.props.onClick as () => void)();
    const earlier = { ok: false, code: "DUPLICATE", detail: { field: "ends_at", recorded: { id: "co", label: "2027-04-01", status: "extended" } } };
    act.send.mockResolvedValue(earlier);
    await f.submit();
    expect(act.send.mock.calls[0][0]).toMatchObject({ companyId: "co", months: 3, endsAt: "2027-01-01" });
    expect(said(f)).toEqual([earlier]);
    expect(act.refresh).toHaveBeenCalled();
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

describe("no form makes an id of its own per content again", () => {
  it("a request id comes from the shared hook; the files that make another kind of id are these", async () => {
    const { readdirSync, readFileSync } = await import("node:fs");
    const files = (readdirSync("src/features", { recursive: true }) as string[]).filter((x) => /components\/.*\.tsx?$/.test(x)).filter((x) => readFileSync(`src/features/${x}`, "utf8").includes("randomUUID")).sort();
    expect(files).toEqual([
      "accounting/components/opening-import.ts", // the import's own id, kept across its batches
      "inventory/components/stock/CountSheet.tsx", // per counted lines: a count is set, not added, so a second save cannot double it
      "inventory/components/stock/doc-client.tsx", // useIntentKey: one id per stock document
      "platform/components/OnboardingWizard.tsx", // one id per visit
      "platform/components/PosEntry.tsx", // the device
      "purchases/components/PurchaseInvoiceForm.tsx", // the post's own id, one per invoice on the screen
      "sales/components/SaleForm.tsx", "sales/components/sale-stash.ts", // one id per sale, kept through a reload
    ]);
  });
});
