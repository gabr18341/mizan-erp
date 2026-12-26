import type { ComponentProps } from "react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { byDocumentBranch, documentPlace } from "@/lib/branch/document-default";
import { keepSale, parseSale, stashKey } from "@/features/sales/components/sale-stash";
import { forget, snapshot, visible } from "@/components/ui/notify-store";
import { driveForm, walk } from "@/lib/__tests__/form-driver";

const act = vi.hoisted(() => ({ receipt: vi.fn(), payment: vi.fn(), advance: vi.fn(), expense: vi.fn(), openS: vi.fn(), openC: vi.fn(), order: vi.fn(), buy: vi.fn(), buyDraft: vi.fn(), replace: vi.fn(), push: vi.fn(), cancel: vi.fn() }));
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string) => k, { has: () => true, raw: (k: string) => k }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useSearchParams: () => new URLSearchParams(), useRouter: () => ({ refresh() {}, push: act.push, replace: act.replace }) }));
// the request itself: what the form sends is what the action gets
vi.mock("@/lib/hooks/useActionForm", () => ({ useActionForm: (f: (i: unknown) => unknown) => ({ submit: f, pending: false, fields: {}, error: null, requestFailed: false, refusal: null, result: undefined }) }));
vi.mock("@/features/sales/actions", () => ({ confirmSaleAction: act.order, postSaleDraftAction: vi.fn(), cancelSaleDraftAction: act.cancel, saleRefsAction: vi.fn(), postReceiptAction: act.receipt, customerDebtsAction: async () => null, setCustomerOpeningAction: act.openC, undoCustomerOpeningAction: vi.fn(), uploadPaymentAttachmentAction: vi.fn() }));
vi.mock("@/features/purchases/actions", () => ({ confirmPurchaseAction: act.buy, itemFlagsAction: vi.fn(), orderLinesAction: vi.fn(), savePurchaseDraftAction: act.buyDraft, postPurchaseReturnAction: vi.fn(), itemBatchesAction: vi.fn(), postSupplierPaymentAction: act.payment, supplierDebtsAction: async () => null, setSupplierOpeningAction: act.openS, undoSupplierOpeningAction: vi.fn() }));
vi.mock("@/features/hr/actions", () => ({ createAdvanceAction: act.advance }));
vi.mock("@/features/accounting/actions", () => ({ postExpenseAction: act.expense, postVoucherAction: vi.fn(), saveJournalAction: vi.fn(), postJournalAction: vi.fn() }));
vi.mock("@/features/sales/quote-actions", () => ({}));
vi.mock("@/features/inventory/actions", () => ({ startCountAction: act.order, saveTransferAction: act.order, saveAdjustmentAction: act.order, saveVoucherAction: act.order }));

import { ExpenseForm } from "@/features/accounting/components/ExpenseForm";
import { JournalEditor } from "@/features/accounting/components/JournalEditor";
import { CountStart } from "@/features/inventory/components/stock/CountStart";
import { TransferEditor } from "@/features/inventory/components/stock/TransferEditor";
import { VoucherEditor } from "@/features/inventory/components/stock/VoucherEditor";
import { WriteOffEditor } from "@/features/inventory/components/stock/WriteOffEditor";
import { QuoteForm } from "@/features/sales/components/QuoteForm";
import { makeSalesService } from "@/features/sales/service";
import type { PostedSale, SaleInput } from "@/types/sales";
import { fail, ok } from "@/lib/actions/result";
import { SaleForm } from "@/features/sales/components/SaleForm";
import { AdvanceForm } from "@/features/hr/components/AdvanceForm";
import { InvoiceHeaderFields } from "@/features/purchases/components/InvoiceFullParts";
import { PurchaseInvoiceForm } from "@/features/purchases/components/PurchaseInvoiceForm";
import { ReturnForm } from "@/features/purchases/components/ReturnForm";
import { SupplierOpening } from "@/features/purchases/components/SupplierOpening";
import { SupplierPaymentForm } from "@/features/purchases/components/SupplierPaymentForm";
import { CollectForm } from "@/features/sales/components/CollectForm";
import { CustomerOpening } from "@/features/sales/components/CustomerOpening";

/** the sentence an element shows: a refusal is an ErrorAlert, the rest their children; and what the notification centre says (T014-2) */
const said = (e: { props: Record<string, unknown> }) => e.props.error ?? e.props.children;
const notes = () => visible(snapshot()).map((n) => n.text);
beforeEach(forget);


const A = "b-a", B = "b-b";
const branches = [{ id: A, code: "A", isActive: true, createdAt: "2026-12-01" }, { id: B, code: "B", isActive: true, createdAt: "2026-12-02" }];
const names = [{ id: A, name: "أ" }, { id: B, name: "ب" }];
/** What a page passes for the boxes and the place with `shell` chosen. */
const shown = <T extends { branchId: string }>(rows: T[], shell: string | null) => ({ boxes: at(rows, shell), place: place(shell) });
const place = (shell: string | null) => documentPlace(branches.map((b) => ({ ...b, nameAr: b.code })), shell, "ar");
type Box = { id: string; name: string; kind: "cash"; currency: "SDG" | "USD"; branchId: string };
const box = (id: string, branchId: string, currency: Box["currency"] = "SDG"): Box => ({ id, name: id, kind: "cash", currency, branchId });
/** The boxes as the page sends them with `shell` chosen. */
const at = <T extends { branchId: string }>(rows: T[], shell: string | null) => byDocumentBranch(rows, (b) => b.branchId, branches, shell);
const two = [box("a-sdg", A), box("b-usd", B, "USD"), box("b-sdg", B)];
// a saved document's link keeps the branch of the address it leaves
const kept = new Map<string, string>();
const sessionStorage = { getItem: (k: string) => kept.get(k) ?? null, setItem: (k: string, v: string) => void kept.set(k, v), removeItem: (k: string) => void kept.delete(k),
  key: (i: number) => [...kept.keys()][i] ?? null, get length() { return kept.size; } };
const location = { search: "", pathname: "/c/purchases/payments/new" };
vi.stubGlobal("document", { querySelector: () => null, querySelectorAll: () => [] }); // no date on the screen that cannot be read (unread-date.ts)
vi.stubGlobal("window", { location, sessionStorage, addEventListener() {}, removeEventListener() {}, requestIdleCallback: () => 0, cancelIdleCallback() {} });
beforeEach(() => { vi.clearAllMocks(); kept.clear(); location.search = ""; });

describe("money forms: the box or branch follows the shell until an amount is typed, then nothing but a choice moves it", () => {
  const collect = (from = shown(two, A), debtors = [{ id: "c1", label: "c1", currency: "SDG" as const }]) => driveForm(<CollectForm companyId="c" debtors={debtors} {...from} />);
  const pay = (from: ReturnType<typeof shown<Box>>, suppliers: ComponentProps<typeof SupplierPaymentForm>["suppliers"]) => driveForm(<SupplierPaymentForm companyId="c" suppliers={suppliers} {...from} />);

  it("collect: follows, settles at the amount, and a retry after a lost answer is the same request", async () => {
    const f = collect();
    f.reprops(shown(two, B));
    expect(f.value("box")).toBe("b-sdg");
    f.reprops(shown(two, A));
    expect(f.value("box")).toBe("a-sdg");
    f.change("amount", "500");
    f.reprops(shown(two, B));
    expect(f.value("box")).toBe("a-sdg");
    act.receipt.mockResolvedValue(undefined); // the answer was lost
    await f.submit();
    f.reprops(shown(two, A));
    await f.submit();
    f.reprops(shown(two, B));
    await f.submit();
    const sent = act.receipt.mock.calls.map(([i]) => i as { cashAccountId: string; requestId: string });
    expect(new Set(sent.map((s) => s.cashAccountId))).toEqual(new Set(["a-sdg"]));
    expect(new Set(sent.map((s) => s.requestId)).size).toBe(1);
    // recorded: the next one follows the shell again
    act.receipt.mockResolvedValue({ ok: true, data: { id: "r", number: "1" }, warnings: [] });
    await f.submit();
    expect(f.value("amount")).toBe("");
    expect(f.value("box")).toBe("b-sdg");
  });

  it("collect, one branch: another customer moves an untouched box only while no amount is typed", () => {
    const boxes = shown([box("usd", A, "USD"), box("sdg", A)], null);
    const debtors = [{ id: "p", label: "p", currency: "SDG" as const }, { id: "d", label: "d", currency: "USD" as const }] as never;
    const f = collect(boxes, debtors);
    f.change("customer", "d", "value");
    expect(f.value("box")).toBe("usd");
    f.change("customer", "p", "value");
    expect(f.value("box")).toBe("sdg");
    f.change("amount", "500");
    f.change("customer", "d", "value");
    expect(f.value("box")).toBe("sdg");
  });

  it("collect: a dollar box that does not fit the next customer leaves no box, and nothing is sent, rather than 500 pounds", async () => {
    const debtors = [{ id: "d", label: "d", currency: "USD" as const }, { id: "p", label: "p", currency: "SDG" as const }] as never;
    const f = collect(shown([box("usd", A, "USD"), box("sdg", A)], null), debtors);
    f.change("amount", "500");
    f.change("customer", "p", "value");
    expect(f.value("box")).toBe("");
    await f.submit();
    expect(act.receipt).not.toHaveBeenCalled();
    f.change("box", "sdg", "value");
    await f.submit();
    expect(act.receipt).toHaveBeenCalledOnce();
  });

  it("supplier payment: the same for the shell, the supplier and a box chosen by hand", async () => {
    const suppliers = [{ id: "p", label: "p", currency: "SDG" as const }, { id: "d", label: "d", currency: "USD" as const }];
    const f = pay(shown(two, A), suppliers);
    f.reprops(shown(two, B));
    f.change("supplier", "d", "value");
    expect(f.value("box")).toBe("b-usd");
    f.change("supplier", "p", "value");
    expect(f.value("box")).toBe("b-sdg");
    f.change("amount", "500");
    f.change("supplier", "d", "value");
    f.reprops(shown(two, A));
    expect(f.value("box")).toBe("b-sdg");
    f.change("box", "b-usd");
    expect(f.value("box")).toBe("b-usd");
    f.change("supplier", "p", "value");
    expect(f.value("box")).toBe("");
    await f.submit();
    expect(act.payment).not.toHaveBeenCalled();
  });

  it("advance", () => {
    const boxes = (shell: string) => shown([{ value: "a", label: "a", branchId: A }, { value: "b", label: "b", branchId: B }], shell);
    const f = driveForm(<AdvanceForm companyId="c" employees={[]} {...boxes(A)} month="2026-12" />);
    f.reprops(boxes(B));
    expect(f.value("box")).toBe("b");
    f.change("amount", "500");
    f.reprops(boxes(A));
    expect(f.value("box")).toBe("b");
  });

  it("expense: from the amount field's own handler (it is uncontrolled)", () => {
    const rows = two.map((b) => ({ ...b, accountId: "x", code: "1", isActive: true }));
    const f = driveForm(<ExpenseForm companyId="c" {...shown(rows, A)} kinds={[{ id: "k", code: "5221", nameAr: "إيجار", nameEn: null }] as never} />);
    f.reprops(shown(rows, B));
    expect(f.value("box")).toBe("b-usd");
    f.change("amount (currency.USD)", "5");
    f.reprops(shown(rows, A));
    expect(f.value("box")).toBe("b-usd");
  });

  it("opening balances: the first line edited settles the branch, and so does sending", async () => {
    const s = driveForm(<SupplierOpening companyId="c" supplier={{ id: "s", currency: "SDG", isActive: true }} opening={null} canSet isOwner branches={names} defaultBranchId={A} />);
    const c = driveForm(<CustomerOpening companyId="c" customer={{ id: "s", currency: "SDG", isCash: false, isActive: true, paymentTermsDays: null }} opening={null} canSet isOwner branches={names} defaultBranchId={A} />);
    for (const [f, amount] of [[s, "amount"], [c, "amountN"]] as const) {
      f.reprops({ defaultBranchId: B });
      expect(f.value("branch")).toBe(B);
      f.change(amount, "500");
      f.reprops({ defaultBranchId: A });
      expect(f.value("branch")).toBe(B);
    }
    act.openS.mockResolvedValue(undefined);
    await s.submit();
    expect(act.openS.mock.calls[0][0]).toMatchObject({ branchId: B });
  });

  it("credit note: its amount settles the branch", () => {
    const f = driveForm(<ReturnForm companyId="c" invoice={null} kind="price_credit" suppliers={[]} branches={names} warehouses={[]} defaultWarehouseId="" place={place(A)} defaultBranchId={A} taxes={[]} />);
    f.reprops({ defaultBranchId: B });
    expect(f.value("branch")).toBe(B);
    f.change("amount", "500");
    f.reprops({ defaultBranchId: A });
    expect(f.value("branch")).toBe(B);
  });

  it("purchase invoice: an extra cost, or a payment box or amount, settles the warehouse whose branch those boxes are of", () => {
    const warehouses = [{ id: "w-a", code: "A", name: "a", branchId: A }, { id: "w-b", code: "B", name: "b", branchId: B }];
    const make = () => driveForm(<PurchaseInvoiceForm companyId="c" mode="full" suppliers={[]} warehouses={warehouses} defaultWarehouseId="w-a" place={place(A)} boxes={two} taxes={[]} usdRate={null} today="2026-12-22"
      can={{ manageSuppliers: false, prices: false, itemsManage: false, rateOverride: false, openInvoice: true }} />);
    const edits: ((f: ReturnType<typeof make>) => void)[] = [
      (f) => { const extras = f.elements().find((e) => "extras" in e.props)!; (extras.props.onChange as (x: unknown[]) => void)([{ key: "x", description: "", amount: "", paidBy: "cash", cashAccountId: "a-sdg" }]); },
      (f) => { (f.elements().find((e) => e.props.name === "pay-mode")!.props.onChange as (v: string) => void)("part"); f.change("box", "a-sdg"); },
      (f) => { (f.elements().find((e) => e.props.name === "pay-mode")!.props.onChange as (v: string) => void)("part"); f.change("payAmount", "5"); },
    ];
    for (const edit of edits) {
      const f = make();
      f.reprops({ defaultWarehouseId: "w-b" });
      expect(f.value("warehouse")).toBe("w-b");
      f.reprops({ defaultWarehouseId: "w-a" });
      edit(f);
      f.reprops({ defaultWarehouseId: "w-b" });
      expect(f.value("warehouse")).toBe("w-a");
    }
  });
});

describe("the forms that started in the shell's branch follow it too until something is entered (round 2)", () => {
  const warehouses = [{ id: "w-a", code: "A", name: "a", nameAr: "a", nameEn: null, branchId: A }, { id: "w-b", code: "B", name: "b", nameAr: "b", nameEn: null, branchId: B }];
  const customers = [{ id: "cash", code: "0", name: "نقدي", isCash: true, currency: "SDG", priceListId: null }, { id: "c1", code: "1", name: "عميل", isCash: false, currency: "SDG", priceListId: null }] as never;
  const own = [box("a-sdg", A), box("b-sdg", B)];
  const sale = (more: object = {}) => driveForm(<SaleForm companyId="c" warehouses={warehouses} customers={customers} boxes={own} taxes={[]} priceLists={[]} usd={null}
    initialWarehouseId="w-a" place={place(A)} canCancelDraft={false} {...more} />);
  const toB = { initialWarehouseId: "w-b", place: place(B) }, toA = { initialWarehouseId: "w-a", place: place(A) };

  it("sale: the warehouse and the untouched payment's box follow together; an amount, a customer or a note settles both", () => {
    const edits: ((f: ReturnType<typeof sale>) => void)[] = [(f) => f.change("amount", "500"), (f) => f.change("customer", "c1", "value"), (f) => f.change("notes", "x"), (f) => f.change("discount", "5")];
    for (const edit of edits) {
      const f = sale();
      f.reprops(toB);
      expect([f.value("warehouse"), f.value("box")]).toEqual(["w-b", "b-sdg"]);
      edit(f);
      f.reprops(toA);
      expect([f.value("warehouse"), f.value("box")]).toEqual(["w-b", "b-sdg"]);
    }
  });
  it("sale: a warehouse chosen by hand stays, and a reopened draft keeps its own", () => {
    const f = sale();
    f.change("warehouse", "w-b", "value");
    f.reprops(toA);
    expect([f.value("warehouse"), f.value("box")]).toEqual(["w-b", "b-sdg"]);
    const draft = { id: "d", createdBy: "u", warehouseId: "w-b", customerId: "cash", discount: "0", notes: "", lines: [], payments: [] };
    expect(sale({ draft }).value("warehouse")).toBe("w-b");
  });
  it("sale: a branch with no warehouse starts on none, offers no box, and is not sent", async () => {
    const f = sale({ initialWarehouseId: "", place: place("b-c") });
    expect([f.value("warehouse"), f.value("box")]).toEqual(["", ""]);
    await f.submit();
    expect(f.elements().find((e) => e.props.label === "warehouse")!.props.error).toBe("chooseWarehouse");
    f.change("warehouse", "w-b", "value");
    expect(f.value("box")).toBe("b-sdg");
  });
  it("quote", () => {
    const f = driveForm(<QuoteForm companyId="c" branches={names} initialBranchId={A} customers={customers} taxes={[]} priceLists={[]} usdRate={null} today="2026-12-22" canOverridePrice={false} />);
    f.reprops({ initialBranchId: B });
    expect(f.value("branch")).toBe(B);
    f.change("discount", "5");
    f.reprops({ initialBranchId: A });
    expect(f.value("branch")).toBe(B);
  });
  it("journal: a description or a line's account settles it", () => {
    const list = branches.map((b) => ({ ...b, nameAr: b.code, nameEn: null })) as never;
    for (const edit of [(f: ReturnType<typeof driveForm>) => f.change("description", "x"),
      (f: ReturnType<typeof driveForm>) => (f.elements().find((e) => e.props.labelHidden)!.props.onChange as (v: string) => void)("acc")]) {
      const f = driveForm(<JournalEditor companyId="c" accounts={[]} branches={list} rate={null} defaultBranchId={A} />);
      f.reprops({ defaultBranchId: B });
      expect(f.value("branch")).toBe(B);
      edit(f);
      f.elements();
      f.reprops({ defaultBranchId: A });
      expect(f.value("branch")).toBe(B);
    }
  });
  it("transfer, write-off, voucher and count; an edited draft keeps its own; none chosen is a field error, not a request", async () => {
    const common = { companyId: "c", today: "2026-12-22", warehouses, fractions: {}, branchNames: {}, canSave: true };
    const head = { note: "", docDate: "", lines: [] };
    const cases = [
      { label: "fromWarehouse", make: (w: string, id?: string) => ({ el: <TransferEditor {...common} place={place(A)} destinations={warehouses} initial={{ ...head, id, sourceWarehouseId: w, destWarehouseId: "", staged: false }} />, key: "sourceWarehouseId" }) },
      { label: "warehouse", make: (w: string, id?: string) => ({ el: <WriteOffEditor {...common} place={place(A)} initial={{ ...head, id, warehouseId: w, reason: "damaged" }} />, key: "warehouseId" }) },
      { label: "warehouse", make: (w: string, id?: string) => ({ el: <VoucherEditor {...common} place={place(A)} direction="receipt" reasons={[]} costVisible={false} initial={{ ...head, id, warehouseId: w, reasonId: "r" }} />, key: "warehouseId" }) },
    ];
    for (const { label, make } of cases) {
      const initialOf = (w: string, id?: string) => ({ initial: (make(w, id).el.props as { initial: object }).initial });
      const f = driveForm(make("w-a").el);
      f.reprops(initialOf("w-b"));
      expect(f.value(label)).toBe("w-b");
      f.change("docNote", "x");
      f.reprops(initialOf("w-a"));
      expect(f.value(label)).toBe("w-b");
      const saved = driveForm(make("w-b", "doc").el);
      expect(saved.value(label)).toBe("w-b");
      const none = driveForm(make("").el);
      (none.elements().find((e) => typeof e.props.onChange === "function" && e.props.today)!.props.onChange as (d: string) => void)("2026-12-22");
      await none.submit();
      expect(none.elements().find((e) => e.props.label === label)!.props.error).toBe("chooseWarehouse");
    }
    const c = driveForm(<CountStart companyId="c" warehouses={warehouses} branchNames={{}} categories={[]} defaultWarehouseId="w-a" place={place(A)} />);
    c.reprops({ defaultWarehouseId: "w-b" });
    expect(c.value("warehouse")).toBe("w-b");
    c.change("docNote", "x");
    c.reprops({ defaultWarehouseId: "w-a" });
    expect(c.value("warehouse")).toBe("w-b");
    const none = driveForm(<CountStart companyId="c" warehouses={warehouses} branchNames={{}} categories={[]} defaultWarehouseId="" place={place("b-c")} />);
    await none.submit();
    expect(none.elements().find((e) => e.props.label === "warehouse")!.props.error).toBe("chooseWarehouse");
    expect(act.order).not.toHaveBeenCalled();
  });
});

describe("no box in the document's branch (round 2)", () => {
  it("collect, payment, advance: empty, a field error at sending, nothing sent; then the chosen one", async () => {
    const lone = [box("a-sdg", A)];
    const f = driveForm(<CollectForm companyId="c" debtors={[{ id: "c1", label: "c1", currency: "SDG" }]} {...shown(lone, B)} />);
    const p = driveForm(<SupplierPaymentForm companyId="c" suppliers={[{ id: "s", label: "s", currency: "SDG" }]} {...shown(lone, B)} />);
    const v = driveForm(<AdvanceForm companyId="c" employees={[]} {...shown([{ value: "a-sdg", label: "a", branchId: A }], B)} month="2026-12" />);
    for (const x of [f, p, v]) {
      expect(x.value("box")).toBe("");
      x.change("amount", "500");
      await x.submit();
      expect(x.elements().find((e) => e.props.label === "box")!.props.error).toBe("chooseBox");
    }
    for (const a of [act.receipt, act.payment, act.advance]) expect(a).not.toHaveBeenCalled();
    f.change("box", "a-sdg", "value");
    await f.submit();
    expect(act.receipt).toHaveBeenCalledOnce();
  });
});

describe("a sale is recorded once and never offered back once posted (T007c rounds 3, 4)", () => {
  const warehouses = [{ id: "w-a", code: "A", name: "a", branchId: A }, { id: "w-b", code: "B", name: "b", branchId: B }];
  const customers = [{ id: "cash", code: "0", name: "نقدي", isCash: true, currency: "SDG", priceListId: null }] as never;
  const line = { key: "l1", itemId: "i", itemUnitId: "u", name: "سكر", unitName: "كيلو", qty: "2", price: "1500.00", code: "S", taxId: null, priceIssue: null };
  const on = (branch: string) => ({ stashScope: { userId: "u", branch }, initialWarehouseId: branch === B ? "w-b" : "w-a", place: place(branch === "all" ? null : branch) });
  const open = (branch: string) => driveForm(<SaleForm companyId="c" warehouses={warehouses} customers={customers} boxes={[box("a-sdg", A), box("b-sdg", B)]} taxes={[]} priceLists={[]} usd={null}
    canCancelDraft={false} {...on(branch)} />, { effects: true });
  const type = (f: ReturnType<typeof open>) => (f.elements().find((e) => "lines" in e.props && "onChange" in e.props)!.props.onChange as (l: unknown[]) => void)([line]);
  /** What «أكمل ما كتبت» would offer a blank sale opened under `branch`. */
  const offered = (branch: string) => parseSale(sessionStorage.getItem(stashKey("c", { userId: "u", branch })), Date.now(), "u");
  const texts = (f: ReturnType<typeof open>) => f.elements().map((e) => e.props.children).filter((c) => c === "stash.found");

  it("typed under A, the shell switched to B, posted: neither A, B nor «all» offers it", async () => {
    const f = open(A);
    type(f);
    f.elements();
    f.reprops(on(B));
    f.elements();
    expect(offered(A)).toBeNull(); // it is on screen under B, not left behind
    act.order.mockResolvedValue({ ok: true, data: { id: "inv" }, warnings: [] });
    await f.submit();
    expect(act.order).toHaveBeenCalledOnce();
    f.unmount();
    for (const b of [A, B, "all"]) {
      expect(offered(b), b).toBeNull();
      expect(texts(open(b)), b).toEqual([]);
    }
  });
  it("its copy under a third branch goes with the post too; another sale, another member's and another company's stay", async () => {
    const f = open(A);
    type(f);
    f.elements();
    f.unmount(); // left: kept under A
    const { saleId } = offered(A)!;
    const sale = { saleId, requestId: null, warehouseId: "w-a", customerId: "cash", draftId: null, lines: [line], payments: [], discount: "", notes: "" };
    for (const [c, u] of [["c", "u"], ["c", "other"], ["c2", "u"]]) keepSale(sessionStorage, c, { userId: u, branch: "all" }, sale, Date.now());
    keepSale(sessionStorage, "c", { userId: "u", branch: B }, { ...sale, saleId: "another" }, Date.now());
    act.order.mockResolvedValue({ ok: true, data: { id: "inv" }, warnings: [] });
    await f.submit();
    f.unmount();
    expect([...kept.keys()].sort()).toEqual([stashKey("c", { userId: "other", branch: "all" }), stashKey("c2", { userId: "u", branch: "all" }), stashKey("c", { userId: "u", branch: B })].sort());
  });
  const press = (f: ReturnType<typeof open>, label: string) => {
    const alert = f.elements().find((e) => e.props.children === "stash.found")!;
    ([...walk(alert.props.action as never)].find((e) => e.props.children === label)!.props.onClick as () => void)();
  };
  const sent = () => act.order.mock.calls.map(([i]) => i as { requestId: string; lines: unknown[]; payments: unknown[] });
  it("the answer is lost, the page reloads: «أكمل ما كتبت» sends the same request again, so the server gives the first invoice back", async () => {
    const f = open(A);
    type(f);
    act.order.mockResolvedValue(undefined);
    await f.submit();
    f.unmount(); // the reload: pagehide keeps it
    const g = open(A);
    press(g, "stash.resume");
    act.order.mockResolvedValue({ ok: true, data: { id: "inv" }, warnings: [] });
    await g.submit();
    const [first, second] = sent();
    expect(second).toEqual(first);
    g.unmount();
    for (const b of [A, B, "all"]) expect(offered(b), b).toBeNull();
  });
  it("the customer's order number comes back with the unfinished sale, and is sent", async () => {
    const f = open(A);
    type(f);
    f.change("customerPoField", "PO-77");
    f.elements();
    f.unmount();
    expect(offered(A)?.po).toBe("PO-77");
    const g = open(A);
    press(g, "stash.resume");
    expect(g.value("customerPoField")).toBe("PO-77");
    act.order.mockResolvedValue({ ok: true, data: { id: "inv" }, warnings: [] });
    await g.submit();
    expect(sent()[0]).toMatchObject({ customerPoNumber: "PO-77" });
  });
  it("changed after the resume it still sends that id: the server's «conflict» is said and nothing recorded; only the next press is a new sale", async () => {
    const f = open(A);
    type(f);
    act.order.mockResolvedValue(undefined);
    await f.submit();
    f.unmount();
    const g = open(A);
    press(g, "stash.resume");
    g.change("notes", "x");
    act.order.mockResolvedValue({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "request_id", code: "conflict" }] } });
    await g.submit();
    expect(g.elements().flatMap((e) => e.props.children)).toContain("maybeRecorded");
    // «افتح القائمة»: of every branch, though this sale is made in branch A (R42)
    expect(link(g, "maybeRecorded")).toBe("/c/sales/invoices");
    await g.submit();
    const ids = sent().map((s) => s.requestId);
    expect(ids[1]).toBe(ids[0]);
    expect(ids[2]).not.toBe(ids[0]);
  });
  it("a refused sale whose draft is reopened by its address (the way back of a fix link) and posted: its copy goes too, whatever its sale id", async () => {
    const f = open(A);
    type(f);
    act.order.mockResolvedValue({ ok: false, code: "INSUFFICIENT_STOCK", detail: { draftId: "D" } });
    await f.submit();
    f.elements();
    f.unmount();
    expect(offered(A)?.draftId).toBe("D");
    const g = driveForm(<SaleForm companyId="c" warehouses={warehouses} customers={customers} boxes={[box("a-sdg", A)]} taxes={[]} priceLists={[]} usd={null} canCancelDraft={false}
      draft={{ id: "D", createdBy: "u", warehouseId: "w-a", customerId: "cash", discount: "0", notes: "", lines: [line], payments: [] }} {...on(A)} />, { effects: true });
    g.elements();
    act.order.mockResolvedValue({ ok: true, data: { id: "D" }, warnings: [] });
    await g.submit();
    expect(offered(A)).toBeNull();
    // and once more as the page is left
    keepSale(sessionStorage, "c", { userId: "u", branch: B }, { saleId: "older", requestId: null, warehouseId: "w-a", customerId: "cash", draftId: "D", lines: [line], payments: [], discount: "", notes: "" }, Date.now());
    g.unmount();
    expect(offered(B)).toBeNull();
  });
  it("a sale kept by the version before the sale ids is offered and resumed whole (the text is that version's own keepSale)", async () => {
    const old = '{"warehouseId":"w-a","customerId":"cash","draftId":null,"discount":"","notes":"للتسليم غداً","lines":[{"key":"k2","itemId":"i","itemUnitId":"u","name":"سكر","unitName":"كيلو","qty":"2","price":"1500.00","code":"S","taxId":null,"priceIssue":null}],"payments":[{"key":"k1","method":"cash","amount":"","auto":true,"cashAccountId":"a-sdg","reference":"","attachmentPath":null}],"userId":"u","at":1}';
    sessionStorage.setItem(stashKey("c", { userId: "u", branch: A }), old.replace('"at":1}', `"at":${Date.now()}}`));
    const f = open(A);
    press(f, "stash.resume");
    expect(f.value("notes")).toBe("للتسليم غداً");
    act.order.mockResolvedValue({ ok: true, data: { id: "inv" }, warnings: [] });
    await f.submit();
    expect(sent()[0]).toMatchObject({ warehouseId: "w-a", customerId: "cash", notes: "للتسليم غداً", lines: [{ itemId: "i", qty: "2", unitPrice: "1500.00" }], payments: [{ method: "cash", cashAccountId: "a-sdg" }] });
    expect(sent()[0].requestId).toMatch(/^[0-9a-f-]{36}$/);
  });
  it("the draft became an invoice with other content: said with a link, and the next press is a new sale with no draft and a new id", async () => {
    const f = open(A);
    type(f);
    act.order.mockResolvedValue({ ok: false, code: "INSUFFICIENT_STOCK", detail: { draftId: "D" } });
    await f.submit();
    f.change("notes", "x");
    act.order.mockResolvedValue({ ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "posted", by: "changed", id: "D", number: "INV-7" } });
    await f.submit();
    expect(act.push).not.toHaveBeenCalled();
    const alert = f.elements().find((e) => said(e) === "code.postedChanged")!;
    expect((alert.props.action as { props: { href: string } }).props.href).toContain("/sales/invoices/D");
    await f.submit();
    const all = act.order.mock.calls.map(([i]) => i as { requestId: string; draftId?: string });
    expect(all.map((x) => x.draftId)).toEqual([undefined, "D", undefined]);
    expect(all[2].requestId).not.toBe(all[1].requestId);
  });
  it("the draft's version goes with every save onto it, is kept with the sale when the page is left, and a colleague's change is said with its link before anything of his is replaced", async () => {
    const f = open(A);
    type(f);
    act.order.mockResolvedValue({ ok: false, code: "INSUFFICIENT_STOCK", detail: { draftId: "D", version: "v1" } });
    await f.submit();
    f.elements();
    f.unmount();
    expect(offered(A)).toMatchObject({ draftId: "D", version: "v1" });
    const g = open(A);
    press(g, "stash.resume");
    act.order.mockResolvedValue({ ok: false, code: "DUPLICATE", detail: { field: "draft", draftId: "D", version: "v2", recorded: { id: "D", label: null, status: "colleague" } } });
    await g.submit();
    const alert = g.elements().find((e) => said(e) === "recorded.colleague")!;
    expect(JSON.stringify(alert.props.action)).toContain("/sales/invoices/D");
    await g.submit();
    expect(act.order.mock.calls.map(([i]) => { const x = i as { draftId?: string; version?: string }; return [x.draftId, x.version]; })).toEqual([[undefined, undefined], ["D", "v1"], ["D", "v2"]]);
  });
  it("«ألغِ المسودة» refused because an earlier press posted it: the next press asks with the same request id, and leaving warns on the way back", async () => {
    const f = open(A);
    f.reprops({ canCancelDraft: true });
    type(f);
    act.order.mockResolvedValue({ ok: false, code: "INSUFFICIENT_STOCK", detail: { draftId: "D" } });
    await f.submit();
    act.cancel.mockResolvedValue({ ok: false, code: "VALIDATION_FAILED" });
    const kept = f.elements().find((e) => e.props.children === "draftKept")!;
    (kept.props.action as { props: { onClick: () => void } }).props.onClick();
    await vi.waitFor(() => expect(f.elements().some((e) => e.props.children === "maybeRecorded")).toBe(true));
    await f.submit();
    const [first, next] = act.order.mock.calls.map(([i]) => i as { requestId: string; draftId?: string });
    expect([next.draftId, next.requestId]).toEqual([undefined, first.requestId]);
    f.unmount();
    expect(offered(A)?.maybe).toBe(true);
  });
  const discard = async (f: ReturnType<typeof open>, answer: object) => {
    act.cancel.mockResolvedValue(answer);
    (f.elements().find((e) => e.props.children === "draftKept")!.props.action as { props: { onClick: () => void } }).props.onClick();
    await vi.waitFor(() => expect(f.elements().some((e) => e.props.children === "draftKept")).toBe(false));
  };
  const shows = (f: ReturnType<typeof open>, text: string) => f.elements().some((e) => said(e) === text) || notes().includes(text);
  it("a draft opened by its address, posted with a lost answer, then «ألغِ المسودة»: the warning stays through edits, until the press it warns about", async () => {
    const g = driveForm(<SaleForm companyId="c" warehouses={warehouses} customers={customers} boxes={[box("a-sdg", A)]} taxes={[]} priceLists={[]} usd={null} canCancelDraft
      draft={{ id: "D", createdBy: "u", warehouseId: "w-a", customerId: "cash", discount: "0", notes: "", lines: [line], payments: [] }} {...on(A)} />);
    act.order.mockResolvedValue(undefined);
    await g.submit();
    await discard(g, { ok: false, code: "VALIDATION_FAILED" });
    g.change("notes", "x");
    g.change("discount", "1");
    expect(shows(g, "maybeRecorded")).toBe(true);
    await g.submit();
    expect(shows(g, "maybeRecorded")).toBe(false);
  });
  it("«ألغِ المسودة» on a draft cancelled already: nothing «may be recorded», now or when the sale is resumed; the next press is a new one", async () => {
    const f = open(A);
    f.reprops({ canCancelDraft: true });
    type(f);
    act.order.mockResolvedValue({ ok: false, code: "INSUFFICIENT_STOCK", detail: { draftId: "D" } });
    await f.submit();
    await discard(f, { ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "cancelled" } });
    expect([shows(f, "maybeRecorded"), shows(f, "code.draftCancelled")]).toEqual([false, true]);
    await f.submit();
    const [first, next] = sent() as { requestId: string; draftId?: string }[];
    expect(next.draftId).toBeUndefined();
    expect(next.requestId).not.toBe(first.requestId);
    f.unmount();
    expect(offered(A)?.maybe).toBe(false);
  });
  it("his own cancel whose answer was lost: pressed again it is done, blamed on nobody", async () => {
    const f = open(A);
    f.reprops({ canCancelDraft: true });
    type(f);
    act.order.mockResolvedValue({ ok: false, code: "INSUFFICIENT_STOCK", detail: { draftId: "D" } });
    await f.submit();
    act.cancel.mockResolvedValue(undefined);
    (f.elements().find((e) => e.props.children === "draftKept")!.props.action as { props: { onClick: () => void } }).props.onClick();
    await new Promise((r) => setTimeout(r));
    await discard(f, { ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "cancelled" } });
    expect([shows(f, "draftDiscarded"), shows(f, "code.draftCancelled")]).toEqual([true, false]);
  });
  it("a draft a colleague changed after a lost press: named with its link; the next press carries its id", async () => {
    const f = open(A);
    type(f);
    act.order.mockResolvedValue({ ok: false, code: "DUPLICATE", detail: { field: "draft", draftId: "D", recorded: { id: "D", label: null, status: "colleague" } } });
    await f.submit();
    const alert = f.elements().find((e) => said(e) === "recorded.colleague")!;
    expect((alert.props.action as { props: { href: string } }).props.href).toContain("/sales/invoices/D");
    await f.submit();
    expect((sent() as { draftId?: string }[]).map((x) => x.draftId)).toEqual([undefined, "D"]);
  });
  // the real service over one draft a colleague posts while this seller has it open; `kept` = what the invoice holds of what was sent first
  const colleaguePosts = (kept: (p: PostedSale) => PostedSale | null | Error) => {
    const made: string[] = [];
    let first: SaleInput | null = null;
    const repo = {
      saveInvoiceDraft: async (_c: string, p: { id?: string }) => {
        if (p.id === "D") return fail("DOCUMENT_NOT_DRAFT", { status: "posted" });
        if (!first) return fail("UNKNOWN");
        made.push(`N${made.length + 1}`);
        return ok({ id: made.at(-1)!, number: null, status: "draft" });
      },
      postInvoice: async (_c: string, id: string) => ok({ id, number: `INV-${id}` }),
      invoiceState: async () => ({ status: "posted", number: "INV-7", postedBy: "him" }), currentUserId: async () => "me", draftNow: async () => null,
      postedSale: async () => {
        const p = first!;
        const r = kept({ warehouseId: p.warehouseId, customerId: p.customerId!, currency: "SDG", discount: p.discount ?? "0", total: p.expectedTotal!, notes: p.notes ?? null,
          lines: p.lines.map((l) => ({ itemId: l.itemId, itemUnitId: l.itemUnitId, qty: l.qty, unitPrice: l.unitPrice })), payments: p.payments.map((x) => ({ method: x.method, currency: "SDG", amount: x.amount, cashAccountId: x.cashAccountId ?? null, reference: null })) } as PostedSale);
        if (r instanceof Error) throw r;
        return r;
      },
    };
    const svc = makeSalesService(repo as never);
    act.order.mockImplementation(async (i: SaleInput) => { if (first) return svc.confirmSale(i); first = i; return { ok: false, code: "INSUFFICIENT_STOCK", detail: { draftId: "D" } }; });
    return made;
  };
  const link = (f: ReturnType<typeof open>, text: string) => [...walk(f.elements().find((e) => said(e) === text)?.props.action as never)].find((e) => e.props.href)?.props.href;
  const startNew = (f: ReturnType<typeof open>) => [...walk(f.elements().find((e) => String(said(e)).startsWith("code.postedByOther"))?.props.action as never)].find((e) => e.props.children === "recorded.startNew")?.props.onClick as (() => void) | undefined;
  it("a colleague posted this very sale: every further press is refused with his invoice, and nothing is recorded twice", async () => {
    const made = colleaguePosts((p) => p);
    const f = open(A);
    type(f);
    for (let n = 0; n < 4; n++) {
      await f.submit();
      if (n) expect(link(f, "code.postedByOtherSame")).toContain("/sales/invoices/D");
    }
    expect(made).toEqual([]);
    const all = sent() as { requestId: string; draftId?: string }[];
    expect(all.map((x) => x.draftId)).toEqual([undefined, "D", "D", "D"]);
    expect(new Set(all.map((x) => x.requestId)).size).toBe(1);
    // typed over with the next customer's sale: told once, then recorded
    f.change("notes", "بيع آخر");
    await f.submit();
    expect(link(f, "code.postedByOtherChanged")).toContain("/sales/invoices/D");
    await f.submit();
    expect(made).toEqual(["N1"]);
  });
  it.each([["other content", (p: PostedSale) => ({ ...p, notes: "غيره" })], ["content that is not there to read", () => null]] as const)(
    "a colleague posted the draft with %s: told, with his invoice, and the next press is a sale of its own", async (_what, kept) => {
      const made = colleaguePosts(kept);
      const f = open(A);
      type(f);
      await f.submit();
      await f.submit();
      f.change("notes", "x");
      expect(link(f, "code.postedByOtherChanged")).toContain("/sales/invoices/D");
      expect(startNew(f)).toBeUndefined(); // the next press is already a sale of its own
      expect(made).toEqual([]);
      await f.submit();
      expect(made).toEqual(["N1"]);
      const all = sent() as { requestId: string; draftId?: string; notes?: string }[];
      expect(all[2]).toMatchObject({ draftId: undefined, notes: "x" });
      expect(all[2].requestId).not.toBe(all[1].requestId);
    });
  it("a colleague posted the draft and his content could not be read: that is not «different», so no press records the goods again", async () => {
    const made = colleaguePosts(() => new Error("read"));
    const f = open(A);
    type(f);
    for (let n = 0; n < 4; n++) await f.submit();
    expect(link(f, "code.postedByOther")).toContain("/sales/invoices/D");
    expect(made).toEqual([]);
    expect(new Set((sent() as { requestId: string }[]).map((x) => x.requestId)).size).toBe(1);
  });
  it("«start a new document» after a colleague posted this very sale: an empty form, and the same goods sold again are a sale of their own", async () => {
    const made = colleaguePosts((p) => p);
    const f = open(A);
    type(f);
    await f.submit();
    await f.submit();
    startNew(f)!();
    expect(f.value("notes")).toBe("");
    type(f);
    await f.submit();
    expect(made).toEqual(["N1"]);
    const all = sent() as { requestId: string; draftId?: string }[];
    expect(all[2].draftId).toBeUndefined();
    expect(all[2].requestId).not.toBe(all[1].requestId);
  });
  it("posted by a colleague while the approval was asked: no content was sent to compare, so the ids stay for the next press to do it", async () => {
    const f = open(A);
    type(f);
    act.order.mockResolvedValue({ ok: false, code: "INSUFFICIENT_STOCK", detail: { draftId: "D" } });
    await f.submit();
    act.order.mockResolvedValue({ ok: false, code: "DOCUMENT_NOT_DRAFT", detail: { status: "posted", by: "other", id: "D", number: "INV-7" } });
    await f.submit();
    expect(link(f, "code.postedByOther")).toContain("/sales/invoices/D");
    await f.submit();
    expect((sent() as { draftId?: string }[])[2].draftId).toBe("D");
  });
  it("a sale that may be recorded already says so again when it is resumed after the conflict", async () => {
    const f = open(A);
    type(f);
    act.order.mockResolvedValue({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "request_id", code: "conflict" }] } });
    await f.submit();
    f.unmount();
    const g = open(A);
    const says = () => g.elements().some((e) => e.props.children === "maybeRecorded");
    expect(says()).toBe(false);
    press(g, "stash.resume");
    expect(says()).toBe(true);
  });
  it("a resumed sale with no draft leaves the draft on the form: its own request id counts", async () => {
    const f = open(A);
    type(f);
    act.order.mockResolvedValue(undefined);
    await f.submit();
    f.unmount();
    const g = open(A);
    type(g);
    act.order.mockResolvedValue({ ok: false, code: "INSUFFICIENT_STOCK", detail: { draftId: "OTHER" } });
    await g.submit();
    (g.elements().find((e) => "lines" in e.props && "onChange" in e.props)!.props.onChange as (l: unknown[]) => void)([]);
    press(g, "stash.resume");
    await g.submit();
    const last = act.order.mock.calls[2][0] as { requestId: string; draftId?: string };
    expect([last.draftId, last.requestId]).toEqual([undefined, sent()[0].requestId]);
  });
  it("a sale the server had already is opened as «recorded before», a new one as confirmed", async () => {
    for (const [replayed, told] of [[true, "savedAgain"], [undefined, "saved"]] as const) {
      forget(); // an orange note stays until it is read: another sale does not take it away (T014-2 fix 1, ruling 2)
      const f = open(A);
      type(f);
      act.order.mockResolvedValue({ ok: true, data: { id: "inv", replayed }, warnings: [] });
      await f.submit();
      expect(act.push).toHaveBeenLastCalledWith("/c/sales/invoices/inv");
      expect(notes()).toEqual([told]);
    }
  });
  it("a sale left under A stays when a different one, opened for a customer under B, is posted", async () => {
    const f = open(A);
    type(f);
    f.elements();
    f.unmount();
    const g = open(B);
    type(g);
    act.order.mockResolvedValue({ ok: true, data: { id: "inv" }, warnings: [] });
    await g.submit();
    g.unmount();
    expect(offered(A)?.lines).toHaveLength(1);
    expect(offered(B)).toBeNull();
  });
  it("a sale not posted is still kept and offered back, under the branch it was left in", async () => {
    const f = open(A);
    type(f);
    f.elements();
    act.order.mockResolvedValue({ ok: false, code: "PERIOD_CLOSED" });
    await f.submit();
    f.reprops(on(B));
    f.elements();
    f.unmount();
    expect(offered(A)).toBeNull();
    expect(offered(B)?.lines).toHaveLength(1);
    expect(texts(open(B))).toEqual(["stash.found"]);
  });
  it("a draft whose warehouse was stopped: named, not moved to the shell's, not sent; inside its branch its lines stay", async () => {
    const draft = { id: "d", createdBy: "u", warehouseId: "w-off", customerId: "cash", discount: "0", notes: "", lines: [line], payments: [] };
    const f = driveForm(<SaleForm companyId="c" warehouses={warehouses} customers={customers} boxes={[box("a-sdg", A), box("b-sdg", B)]} taxes={[]} priceLists={[]} usd={null} canCancelDraft={false}
      draft={draft} stoppedWarehouse={{ id: "w-off", name: "القديم", branchId: A }} {...on(B)} />);
    expect([f.value("warehouse"), f.value("box")]).toEqual(["w-off", "a-sdg"]);
    expect(f.elements().some((e) => e.props.children === "warehouseStopped")).toBe(true);
    await f.submit();
    expect(act.order).not.toHaveBeenCalled();
    f.change("warehouse", "w-a", "value");
    expect(f.elements().find((e) => "lines" in e.props)!.props.lines).toHaveLength(1);
    f.change("warehouse", "w-b", "value");
    expect(f.elements().find((e) => "lines" in e.props)!.props.lines).toHaveLength(0);
  });
});

describe("round 3: payments", () => {
  const suppliers = [{ id: "p", name: "p", code: "p", currency: "SDG", isActive: true, paymentTermsDays: null }, { id: "d", name: "d", code: "d", currency: "USD", isActive: true, paymentTermsDays: null }] as never;
  const warehouses = [{ id: "w-a", code: "A", name: "a", branchId: A }, { id: "w-b", code: "B", name: "b", branchId: B }];
  const lines = [{ id: "l", itemId: "i", itemCode: "S", itemName: "سكر", unitId: "u", unitName: "كيلو", factor: 1, qty: 2, unitCost: 10, discount: 0, taxId: null, batchNo: null, expiryDate: null, trackBatches: false, orderLineId: null }];
  const draft = { id: "d1", status: "draft", warehouseId: "w-a", supplierId: "p", currency: "SDG", lines, draftPayments: [], extraCosts: [{ amount: 5, description: "نقل", paidBy: "cash", cashAccountId: "a-sdg" }] } as never;
  const buy = (boxes: Box[], more: object = {}) => driveForm(<PurchaseInvoiceForm companyId="c" mode="full" suppliers={suppliers} warehouses={warehouses} defaultWarehouseId="w-a" place={place(A)} boxes={boxes} taxes={[]} usdRate="2600" today="2026-12-22"
    can={{ manageSuppliers: false, prices: false, itemsManage: false, rateOverride: true, openInvoice: true }} draft={draft} {...more} />);
  const mode = (f: ReturnType<typeof buy>, v: string) => (f.elements().find((e) => e.props.name === "pay-mode")!.props.onChange as (v: string) => void)(v);
  const button = (f: ReturnType<typeof buy>, label: string) => f.elements().find((e) => e.props.children === label && "onClick" in e.props)!.props.onClick as () => void;

  it("purchase invoice: a retry after a lost answer is the same request though a new box now sorts first", async () => {
    const f = buy([box("a-sdg", A)]);
    mode(f, "paid");
    act.buy.mockResolvedValue(undefined);
    location.search = `?branch=${A}`;
    await f.submit();
    // told to look in the list first: of every branch, not the shell's alone (R42)
    expect(f.elements().map((e) => (e.props.action as { props?: { href?: string } } | undefined)?.props?.href)).toContain("/c/purchases/invoices");
    f.reprops({ boxes: [box("a-new", A), box("a-sdg", A)] });
    await f.submit();
    const sent = act.buy.mock.calls.map(([i]) => i as { postRequestId: string; invoice: { payments: { cashAccountId: string }[] } });
    expect(sent.map((x) => x.invoice.payments[0].cashAccountId)).toEqual(["a-sdg", "a-sdg"]);
    expect(sent[1].postRequestId).toBe(sent[0].postRequestId);
  });
  it("purchase invoice: a part amount never moves to a dollar box with a dollar supplier: the box is asked for", async () => {
    const f = buy([box("a-sdg", A), box("a-usd", A, "USD")]);
    mode(f, "part");
    f.change("payAmount", "500");
    f.change("supplier", "d", "value");
    expect(f.value("box")).toBe("");
    await f.submit();
    expect(act.buy).not.toHaveBeenCalled();
    expect(f.elements().find((e) => e.props.label === "box")!.props.error).toBe("chooseBox");
  });
  it("purchase invoice: a draft is not saved without its typed payment, nor «paid» from no box; on credit it is", async () => {
    const f = buy([box("a-sdg", A), box("a-usd", A, "USD")]);
    const error = (g: typeof f, label: string) => g.elements().find((e) => e.props.label === label)?.props.error;
    mode(f, "part");
    f.change("payAmount", "500");
    f.change("supplier", "d", "value");
    button(f, "saveDraft")();
    expect(act.buyDraft).not.toHaveBeenCalled();
    expect(error(f, "box")).toBe("chooseBox");
    const none = buy([box("b-sdg", B)]);
    mode(none, "paid");
    button(none, "saveDraft")();
    expect(act.buyDraft).not.toHaveBeenCalled();
    expect(none.elements().filter((e) => e.props.children === "noBox")).not.toHaveLength(0);
    act.buyDraft.mockResolvedValue({ ok: false, code: "X" });
    mode(none, "credit");
    button(none, "saveDraft")();
    expect(act.buyDraft).toHaveBeenCalledOnce();
    f.change("box", "a-usd");
    button(f, "saveDraft")();
    expect(act.buyDraft.mock.calls[1][0].invoice.payments).toMatchObject([{ amount: "500", cashAccountId: "a-usd" }]);
  });
  it("purchase invoice of an order or a draft: «another» leaves its address (the page keys the form on it), so the order receives its rest later", async () => {
    const order = { id: "O", number: "PO-1", supplierId: "p", warehouseId: "w-a", lines: [{ id: "ol", itemId: "i", itemCode: "S", itemName: "s", unitId: "u", unitName: "k", factor: 1, qty: 10, receivedQty: 0, unitCost: 5, trackBatches: false }] };
    act.buy.mockResolvedValue({ ok: true, data: { draftId: "d1", post: { id: "1", number: "1" } }, warnings: [] });
    for (const [search, more] of [["order=O", { draft: null, order }], ["draft=d1", {}]] as const) {
      location.search = `?${search}&branch=${A}`;
      const f = buy([box("a-sdg", A)], more);
      await f.submit();
      button(f, "anotherFull")();
      expect(act.replace).toHaveBeenLastCalledWith(`/c/purchases/payments/new?branch=${A}`);
    }
  });
  it("purchase draft: the page read again after the post keeps the success panel; opened later it says the invoice is recorded", async () => {
    const f = buy([box("a-sdg", A)]);
    act.buy.mockResolvedValue({ ok: true, data: { draftId: "d1", post: { id: "d1", number: "P-1" } }, warnings: [] });
    await f.submit();
    const done = { draft: { ...(draft as object), status: "posted", number: "P-1" } };
    f.reprops(done);
    expect(f.elements().some((e) => e.props.testId === "purchase-posted")).toBe(true);
    const later = buy([box("a-sdg", A)], done);
    expect(later.elements().map((e) => e.props.children)).toEqual(expect.arrayContaining(["postedAgain"]));
    expect(later.elements().some((e) => "onSubmit" in e.props)).toBe(false);
  });
  it("purchase invoice: another branch's warehouse clears the extra cost's box; «another» starts from the default, with no old rate, date or note", async () => {
    const f = buy([box("a-sdg", A), box("b-sdg", B)]);
    f.change("warehouse", "w-b");
    expect((f.elements().find((e) => "extras" in e.props)!.props.extras as { cashAccountId: string }[])[0].cashAccountId).toBe("");
    const header = () => f.elements().find((e) => "onDueAuto" in e.props)!.props;
    (header().onChange as (p: object) => void)({ rate: "2700", invoiceDate: "2026-12-01" });
    f.change("notes", "x");
    mode(f, "paid");
    act.buy.mockResolvedValue({ ok: true, data: { draftId: "d1", post: { id: "1", number: "1" } }, warnings: [] });
    await f.submit();
    f.reprops({ draft: null }); // as an address that names none: the form itself starts over
    button(f, "anotherFull")();
    // as a form just opened: nothing of the last invoice, its supplier, draft and way of paying included
    expect(f.elements().find((e) => e.props.name === "pay-mode")!.props.value).toBe("credit");
    expect([f.value("supplier"), f.elements().filter((e) => "rowError" in e.props).length]).toEqual(["", 0]);
    expect([f.value("warehouse"), f.value("notes"), header().rate, header().invoiceDate]).toEqual(["w-a", "", "", ""]);
    f.reprops({ defaultWarehouseId: "w-b" });
    expect(f.value("warehouse")).toBe("w-b");
  });
  it("collect: a dollar customer starts on the branch's dollar box, and the amount names the currency", () => {
    const f = driveForm(<CollectForm companyId="c" debtors={[{ id: "d", label: "d", currency: "USD" }]} {...shown([box("a-sdg", A), box("a-usd", A, "USD"), box("b-usd", B, "USD")], A)} />);
    expect(f.value("box")).toBe("a-usd");
    f.change("box", "a-sdg", "value");
    expect(f.elements().find((e) => e.props.label === "box")!.props.value).toBe("a-sdg");
  });
  it("supplier payment opened from an invoice of A while the shell shows B: A's box carries its branch; recorded, the page leaves the invoice's place", async () => {
    location.search = `?supplier=s&at=${A}&branch=${B}`;
    const f = driveForm(<SupplierPaymentForm companyId="c" suppliers={[{ id: "s", label: "s", currency: "SDG" }]} boxes={at(two, A)} place={{ ...place(A), shell: B }} />);
    expect(f.value("box")).toBe("a-sdg");
    const options = f.elements().find((e) => e.props.label === "box")!.props.options as { value: string; label: string }[];
    expect(Object.fromEntries(options.map((o) => [o.value, o.label]))).toEqual({ "a-sdg": "a-sdg — A", "b-sdg": "b-sdg" });
    f.change("amount", "5");
    act.payment.mockResolvedValue({ ok: true, data: { id: "1", number: "1" }, warnings: [] });
    await f.submit();
    expect(act.replace).toHaveBeenCalledWith(`/c/purchases/payments/new?supplier=s&branch=${B}`, { scroll: false });
  });
  it("picking the option already shown settles the field like any choice", () => {
    const f = driveForm(<CollectForm companyId="c" debtors={[{ id: "c1", label: "c1", currency: "SDG" }]} {...shown(two, A)} />);
    (f.elements().find((e) => e.props.label === "box")!.props.onSame as (v: string) => void)("a-sdg");
    f.reprops(shown(two, B));
    expect(f.value("box")).toBe("a-sdg");
  });
});

describe("the supplier's invoice date (T009)", () => {
  const warehouses = [{ id: "w-a", code: "A", name: "a", branchId: A }];
  const line = { id: "l", itemId: "i", itemCode: "S", itemName: "سكر", unitId: "u", unitName: "كيلو", factor: 1, qty: 2, unitCost: 10, discount: 0, taxId: null, batchNo: null, expiryDate: null, trackBatches: false, orderLineId: null };
  const form = (draft: object | undefined, terms: number | null) => driveForm(<PurchaseInvoiceForm companyId="c" mode="full" suppliers={[{ id: "s", code: "1", name: "s", currency: "SDG", isActive: true, paymentTermsDays: terms }] as never}
    initialSupplierId="s" warehouses={warehouses} defaultWarehouseId="w-a" place={place(A)} boxes={two} taxes={[]} usdRate={null} today="2026-12-22" draft={draft as never}
    can={{ manageSuppliers: false, prices: false, itemsManage: false, rateOverride: false, openInvoice: true }} />);
  const header = (f: ReturnType<typeof form>) => f.elements().find((e) => "supplierDate" in e.props)!.props as { supplierDate: string; dueDate: string; dueMode: string };

  it("a draft opened again shows it, counts the due date from it, and sends it", async () => {
    const f = form({ id: "d", status: "draft", supplierId: "s", warehouseId: "w-a", supplierInvoiceDate: "2026-12-01", invoiceDate: null, dueDate: null, currency: "SDG", lines: [line], extraCosts: [], draftPayments: [], exchangeRate: null, notes: null }, 30);
    expect(header(f)).toMatchObject({ supplierDate: "2026-12-01", dueDate: "2026-12-31", dueMode: "auto" });
    act.buy.mockResolvedValue(undefined);
    await f.submit();
    expect(act.buy.mock.calls[0][0].invoice).toMatchObject({ supplierInvoiceDate: "2026-12-01", dueDate: null });
  });
  it("the hint under the due date says what it is counted from, by the supplier's terms", () => {
    const hint = (termsDays: number | null, supplierDate = "2026-12-01") => driveForm(<InvoiceHeaderFields invoiceNo="" supplierDate={supplierDate} invoiceDate="" dueDate="" dueMode="auto" termsDays={termsDays} onDueAuto={() => {}} rate="" currency="SDG"
      today="2026-12-22" usdRate={null} canRate={false} errors={{}} onChange={() => {}} />).elements().find((e) => e.props.label === "dueDate")!.props.hint;
    expect([30, 0, null].map((d) => hint(d))).toEqual(["dueDateAutoSupplier", "dueDateAutoSupplierZero", "dueDateAutoSupplierDay"]);
    expect([30, 0, null].map((d) => hint(d, ""))).toEqual(["dueDateAuto", "dueDateAutoZero", "dueDateAutoNoTerms"]);
  });
  it("the payment form shows the day a debt is due by, and says when it is not the order they are settled in", () => {
    const debt = (id: string, effective?: string) => ({ kind: "invoice", invoice_id: id, credit_id: null, number: id, currency: "SDG", doc_date: "2026-12-01", due_date: null, ...(effective ? { effective_due_date: effective } : {}), owed: 1, open: 1 });
    const pay = (items: object[]) => driveForm(<SupplierPaymentForm companyId="c" suppliers={[{ id: "s", label: "s", currency: "SDG" }]} initialSupplier="s" initialItems={items as never} {...shown(two, A)} />).elements();
    const due = (els: ReturnType<typeof pay>) => { const t = els.find((e) => "columns" in e.props)!.props as { rows: unknown[]; columns: { key: string; cell: (r: unknown) => unknown }[] }; return JSON.stringify(t.rows.map((r) => t.columns.find((c) => c.key === "due")!.cell(r))); };
    const says = (els: ReturnType<typeof pay>) => els.some((e) => e.props.testId === "pay-order-note");
    const dated = pay([debt("A"), debt("D", "2026-10-13")]);
    expect(due(dated)).toContain("13/10/2026");
    expect(says(dated)).toBe(true);
    expect(says(pay([debt("A")]))).toBe(false);
  });
});

describe("a note never carries the only copy of what is needed later (T014-2 fix 1, ruling 3)", () => {
  const back = "/c/sales/invoices/i1";
  const onward = (f: ReturnType<typeof driveForm>) => f.elements().filter((e) => e.props.href === back).length;
  it("«ارجع إلى حيث كنت» is on the page once a customer paid or a supplier was paid, beside the note with the document", async () => {
    const f = driveForm(<CollectForm companyId="c" debtors={[{ id: "c1", label: "c1", currency: "SDG" }]} {...shown(two, A)} back={back} canOpenReceipt />);
    const g = driveForm(<SupplierPaymentForm companyId="c" suppliers={[{ id: "s", label: "s", currency: "SDG" }]} {...shown(two, A)} back={back} />);
    act.receipt.mockResolvedValue(ok({ id: "r1", number: "REC-1" }));
    act.payment.mockResolvedValue(ok({ id: "p1", number: "PAY-1" }));
    for (const [form, doc] of [[f, "REC-1"], [g, "PAY-1"]] as const) {
      const before = onward(form);
      form.change("amount", "500");
      await form.submit();
      expect(onward(form)).toBe(before + 1);
      expect(visible(snapshot()).find((n) => n.doc?.label === doc)?.doc?.href).toContain("/c/");
    }
  });
  it("an expense paid from another branch's box: that the list below does not show it stays on the page until the list does", async () => {
    act.expense.mockResolvedValue(ok({ number: "EXP-1" }));
    const open = (shell: string) => driveForm(<ExpenseForm companyId="c" {...(shown(two, B) as { boxes: never[]; place: ReturnType<typeof place> })} listBranch={shell} kinds={[{ id: "k", code: "5221", nameAr: "إيجار", nameEn: null }] as never} />);
    const away = (f: ReturnType<typeof driveForm>) => f.elements().some((e) => e.props["data-testid"] === "saved-elsewhere");
    for (const [shell, told] of [[A, true], [B, false]] as const) {
      const f = open(shell);
      vi.stubGlobal("FormData", class { get(k: string) { return { amount: "5", kind: "k", box: "b-sdg" }[k] ?? ""; } });
      try { await f.submit(); } finally { vi.unstubAllGlobals(); vi.stubGlobal("document", { querySelector: () => null, querySelectorAll: () => [] }); vi.stubGlobal("window", { location, sessionStorage, addEventListener() {}, removeEventListener() {}, requestIdleCallback: () => 0, cancelIdleCallback() {} }); }
      expect(away(f), shell).toBe(told);
    }
  });
});
