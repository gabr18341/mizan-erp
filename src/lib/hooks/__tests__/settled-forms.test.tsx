import type { ComponentProps } from "react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { byDocumentBranch } from "@/lib/branch/document-default";
import { driveForm } from "@/lib/__tests__/form-driver";

const act = vi.hoisted(() => ({ receipt: vi.fn(), payment: vi.fn(), advance: vi.fn(), expense: vi.fn(), openS: vi.fn(), openC: vi.fn(), order: vi.fn() }));
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string) => k, { has: () => true, raw: (k: string) => k }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh() {}, push() {} }) }));
// the request itself: what the form sends is what the action gets
vi.mock("@/lib/hooks/useActionForm", () => ({ useActionForm: (f: (i: unknown) => unknown) => ({ submit: f, pending: false, fields: {}, error: null, requestFailed: false, refusal: null, result: undefined }) }));
vi.mock("@/features/sales/actions", () => ({ postReceiptAction: act.receipt, customerDebtsAction: async () => null, setCustomerOpeningAction: act.openC, undoCustomerOpeningAction: vi.fn(), uploadPaymentAttachmentAction: vi.fn() }));
vi.mock("@/features/purchases/actions", () => ({ postSupplierPaymentAction: act.payment, supplierDebtsAction: async () => null, setSupplierOpeningAction: act.openS, undoSupplierOpeningAction: vi.fn() }));
vi.mock("@/features/hr/actions", () => ({ createAdvanceAction: act.advance }));
vi.mock("@/features/accounting/actions", () => ({ postExpenseAction: act.expense, postVoucherAction: vi.fn() }));

import { ExpenseForm } from "@/features/accounting/components/ExpenseForm";
import { AdvanceForm } from "@/features/hr/components/AdvanceForm";
import { PurchaseInvoiceForm } from "@/features/purchases/components/PurchaseInvoiceForm";
import { ReturnForm } from "@/features/purchases/components/ReturnForm";
import { SupplierOpening } from "@/features/purchases/components/SupplierOpening";
import { SupplierPaymentForm } from "@/features/purchases/components/SupplierPaymentForm";
import { CollectForm } from "@/features/sales/components/CollectForm";
import { CustomerOpening } from "@/features/sales/components/CustomerOpening";

const A = "b-a", B = "b-b";
const branches = [{ id: A, code: "A", isActive: true, createdAt: "2026-12-01" }, { id: B, code: "B", isActive: true, createdAt: "2026-12-02" }];
const names = [{ id: A, name: "أ" }, { id: B, name: "ب" }];
type Box = { id: string; name: string; kind: "cash"; currency: "SDG" | "USD"; branchId: string };
const box = (id: string, branchId: string, currency: Box["currency"] = "SDG"): Box => ({ id, name: id, kind: "cash", currency, branchId });
/** The boxes as the page sends them with `shell` chosen. */
const at = <T extends { branchId: string }>(rows: T[], shell: string | null) => byDocumentBranch(rows, (b) => b.branchId, branches, shell);
const two = [box("a-sdg", A), box("b-usd", B, "USD"), box("b-sdg", B)];
beforeEach(() => vi.clearAllMocks());

describe("money forms: the box or branch follows the shell until an amount is typed, then nothing but a choice moves it", () => {
  const collect = (boxes = at(two, A), debtors = [{ id: "c1", label: "c1", currency: "SDG" as const }]) => driveForm(<CollectForm companyId="c" debtors={debtors} boxes={boxes} />);
  const pay = (boxes: ComponentProps<typeof SupplierPaymentForm>["boxes"], suppliers: ComponentProps<typeof SupplierPaymentForm>["suppliers"]) => driveForm(<SupplierPaymentForm companyId="c" suppliers={suppliers} boxes={boxes} />);

  it("collect: follows, settles at the amount, and a retry after a lost answer is the same request", async () => {
    const f = collect();
    f.reprops({ boxes: at(two, B) });
    expect(f.value("box")).toBe("b-sdg");
    f.reprops({ boxes: at(two, A) });
    expect(f.value("box")).toBe("a-sdg");
    f.change("amount", "500");
    f.reprops({ boxes: at(two, B) });
    expect(f.value("box")).toBe("a-sdg");
    act.receipt.mockResolvedValue(undefined); // the answer was lost
    await f.submit();
    f.reprops({ boxes: at(two, A) });
    await f.submit();
    f.reprops({ boxes: at(two, B) });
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
    const boxes = at([box("usd", A, "USD"), box("sdg", A)], null);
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
    const f = collect(at([box("usd", A, "USD"), box("sdg", A)], null), debtors);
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
    const f = pay(at(two, A), suppliers);
    f.reprops({ boxes: at(two, B) });
    f.change("supplier", "d", "value");
    expect(f.value("box")).toBe("b-usd");
    f.change("supplier", "p", "value");
    expect(f.value("box")).toBe("b-sdg");
    f.change("amount", "500");
    f.change("supplier", "d", "value");
    f.reprops({ boxes: at(two, A) });
    expect(f.value("box")).toBe("b-sdg");
    f.change("box", "b-usd");
    expect(f.value("box")).toBe("b-usd");
    f.change("supplier", "p", "value");
    expect(f.value("box")).toBe("");
    await f.submit();
    expect(act.payment).not.toHaveBeenCalled();
  });

  it("advance", () => {
    const boxes = (shell: string) => byDocumentBranch([{ value: "a", label: "a", b: A }, { value: "b", label: "b", b: B }], (x) => x.b, branches, shell);
    const f = driveForm(<AdvanceForm companyId="c" employees={[]} boxes={boxes(A)} month="2026-12" />);
    f.reprops({ boxes: boxes(B) });
    expect(f.value("box")).toBe("b");
    f.change("amount", "500");
    f.reprops({ boxes: boxes(A) });
    expect(f.value("box")).toBe("b");
  });

  it("expense: from the amount field's own handler (it is uncontrolled)", () => {
    const rows = two.map((b) => ({ ...b, accountId: "x", code: "1", isActive: true }));
    const f = driveForm(<ExpenseForm companyId="c" boxes={at(rows, A)} kinds={[{ id: "k", code: "5221", nameAr: "إيجار", nameEn: null }] as never} />);
    f.reprops({ boxes: at(rows, B) });
    expect(f.value("box")).toBe("b-usd");
    f.change("amount (currency.USD)", "5");
    f.reprops({ boxes: at(rows, A) });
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
    const f = driveForm(<ReturnForm companyId="c" invoice={null} kind="price_credit" suppliers={[]} branches={names} warehouses={[]} defaultWarehouseId="" defaultBranchId={A} taxes={[]} />);
    f.reprops({ defaultBranchId: B });
    expect(f.value("branch")).toBe(B);
    f.change("amount", "500");
    f.reprops({ defaultBranchId: A });
    expect(f.value("branch")).toBe(B);
  });

  it("purchase invoice: an extra cost, or a payment box or amount, settles the warehouse whose branch those boxes are of", () => {
    const warehouses = [{ id: "w-a", code: "A", name: "a", branchId: A }, { id: "w-b", code: "B", name: "b", branchId: B }];
    const make = () => driveForm(<PurchaseInvoiceForm companyId="c" mode="full" suppliers={[]} warehouses={warehouses} defaultWarehouseId="w-a" boxes={two} taxes={[]} usdRate={null} today="2026-12-22"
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
