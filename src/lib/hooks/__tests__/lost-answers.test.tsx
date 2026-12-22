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
};

// an import: the file is corrected and read again between the two presses
const file = (name: string) => (f: Driven) => { (f.elements().find((e) => "onFile" in e.props)!.props.onFile as (x: unknown) => void)({ name }); };
const settle = () => new Promise((r) => setTimeout(r, 5));
const importPress = (label: string) => async (f: Driven) => { await settle(); await click(label)(f); };
documents["customers import"] = { form: () => <PartyImport companyId="c" kind="customers" listHref="/c/sales/customers" />, type: file("a.csv"), edit: file("b.csv"), press: importPress("apply.customers") };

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
