import { NextIntlClientProvider } from "next-intl";
import type { ComponentProps, ReactElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { defaultWarehouseId } from "@/features/inventory/components/stock/default-warehouse";
import { byDocumentBranch, documentPlace } from "@/lib/branch/document-default";
import type { OrderDetail, PurchaseInvoiceDetail, SupplierRow } from "@/types/purchases";
import type { CashBoxRef, WarehouseRef } from "@/types/sales";
import { OrderForm } from "../components/OrderForm";
import { PurchaseInvoiceForm } from "../components/PurchaseInvoiceForm";
import { ReturnForm } from "../components/ReturnForm";
import { ShortagesToOrders } from "../components/ShortagesToOrders";
import { SupplierPaymentForm } from "../components/SupplierPaymentForm";

vi.mock("next/navigation", () => ({ useRouter: () => ({}), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("../actions", () => ({}));
vi.mock("@/features/sales/actions", () => ({}));

// the case of the defect (e2e/full-cycle.spec.ts): «B2» sorts before «MAIN» and each branch's warehouse is its default for sales
const MAIN = "b-main", B2 = "b-2";
const branches = [
  { id: B2, code: "B2", isActive: true, createdAt: "2026-12-02T10:00:00Z" },
  { id: MAIN, code: "MAIN", isActive: true, createdAt: "2026-12-01T09:00:00Z" },
];
const warehouses: WarehouseRef[] = [
  { id: "w-2", code: "B2", name: "مخزن الثاني", branchId: B2, isDefaultSales: true },
  { id: "w-main", code: "MAIN", name: "المخزن الرئيسي", branchId: MAIN, isDefaultSales: true },
];
const box = (id: string, branchId: string, currency: "SDG" | "USD" = "SDG"): CashBoxRef => ({ id, name: id, kind: "cash", currency, branchId });
const at = (current: string | null) => defaultWarehouseId(warehouses, branches, current);
const named = branches.map((b) => ({ ...b, nameAr: b.code === "B2" ? "الثاني" : "الرئيسي" }));
const place = (current: string | null) => documentPlace(named, current, "ar");
const suppliers = [{ id: "s1", code: "S1", name: "مورد", currency: "SDG", isActive: true, paymentTermsDays: null }] as unknown as SupplierRow[];

const render = (el: ReactElement) => renderToStaticMarkup(<NextIntlClientProvider locale="ar" messages={ar} timeZone="Africa/Khartoum">{el}</NextIntlClientProvider>);
/** The values of the chosen options, in the order of the page's selects. */
const chosen = (html: string) => [...html.matchAll(/<option[^>]*>/g)].map((m) => m[0]).filter((o) => / selected=""/.test(o)).map((o) => /value="([^"]*)"/.exec(o)?.[1]);

type InvoiceProps = ComponentProps<typeof PurchaseInvoiceForm>;
const invoice = (p: Partial<InvoiceProps>) => chosen(render(
  <PurchaseInvoiceForm companyId="c1" mode="full" suppliers={suppliers} warehouses={warehouses} defaultWarehouseId={at(null)} place={place(null)} boxes={[]} taxes={[]} usdRate={null} today="2026-12-22"
    can={{ manageSuppliers: false, prices: false, itemsManage: false, rateOverride: false, openInvoice: true }} {...p} />));

describe("a new purchase document starts in the shell's branch, else the main one (R42)", () => {
  it("purchase invoice: the main branch's warehouse with «all branches», the chosen branch's otherwise; the boxes offered are that branch's", () => {
    expect(invoice({})).toEqual(["w-main"]);
    expect(invoice({ defaultWarehouseId: at(B2) })).toEqual(["w-2"]);
    expect(invoice({ mode: "quick", boxes: [box("x-2", B2), box("x-main", MAIN)] })).toEqual(["w-main", "x-main"]);
  });
  it("purchase invoice: a draft or a source order keeps its warehouse", () => {
    const draft = { id: "d", status: "draft", warehouseId: "w-2", supplierId: "s1", currency: "SDG", lines: [], extraCosts: [], draftPayments: [] } as unknown as PurchaseInvoiceDetail;
    const order = { id: "o", number: "PO-1", warehouseId: "w-2", supplierId: "s1", lines: [] } as unknown as OrderDetail;
    expect(invoice({ draft })[0]).toBe("w-2");
    expect(invoice({ order })[0]).toBe("w-2");
  });
  it("purchase invoice: the link of a draft posted since is drawn on the server as a notice, no form", () => {
    const html = render(<PurchaseInvoiceForm companyId="c1" mode="full" suppliers={suppliers} warehouses={warehouses} defaultWarehouseId="w-2" place={place(null)} boxes={[]} taxes={[]} usdRate={null} today="2026-12-22"
      can={{ manageSuppliers: false, prices: false, itemsManage: false, rateOverride: false, openInvoice: true }} draft={{ id: "d", number: "P-9", status: "posted", lines: [], extraCosts: [], draftPayments: [] } as unknown as PurchaseInvoiceDetail} />);
    expect(html).toContain("/c1/purchases/invoices/d");
    expect(html).not.toContain("<form");
  });
  it("purchase order, and the orders made from shortages (a link's warehouse wins)", () => {
    const order = (o?: OrderDetail) => chosen(render(<OrderForm companyId="c1" suppliers={suppliers} warehouses={warehouses} defaultWarehouseId={at(null)} place={place(null)} today="2026-12-22" canManageSuppliers={false} order={o} />));
    expect(order()).toEqual(["w-main"]);
    expect(order({ id: "o", warehouseId: "w-2", supplierId: "s1", lines: [] } as unknown as OrderDetail)).toEqual(["w-2"]);
    const shortages = (initial?: string) => chosen(render(<ShortagesToOrders companyId="c1" warehouses={warehouses} defaultWarehouseId={at(null)} place={place(null)} branch={null} initialWarehouse={initial} />));
    expect(shortages()).toEqual(["w-main"]);
    expect(shortages("w-2")).toEqual(["w-2"]);
    expect(shortages("gone")).toEqual(["w-main"]);
  });
  it("a return without an invoice: the warehouse of the goods, the branch of a credit note", () => {
    const ret = (kind: "goods" | "price_credit") => chosen(render(<ReturnForm companyId="c1" invoice={null} kind={kind} suppliers={suppliers} taxes={[]} warehouses={warehouses}
      defaultWarehouseId={at(null)} place={place(null)} defaultBranchId={MAIN} branches={[{ id: B2, name: "الثاني" }, { id: MAIN, name: "الرئيسي" }]} />));
    expect(ret("goods")).toEqual(["w-main"]);
    expect(ret("price_credit")).toEqual([MAIN]);
  });
  it("supplier payment: a box of the document branch, there in the supplier's currency first; never another branch's box for its currency", () => {
    const pay = (boxes: CashBoxRef[], current: string | null, currency: "SDG" | "USD" = "SDG") => chosen(render(
      <SupplierPaymentForm companyId="c1" suppliers={[{ id: "s1", label: "مورد", currency }]} boxes={byDocumentBranch(boxes, (b) => b.branchId, branches, current)} place={place(current)} initialItems={null} />));
    const boxes = [box("a-2", B2), box("a-main", MAIN), box("usd-main", MAIN, "USD")];
    expect(pay(boxes, null)).toEqual(["a-main"]);
    expect(pay(boxes, B2)).toEqual(["a-2"]);
    expect(pay(boxes, null, "USD")).toEqual(["usd-main"]);
    expect(pay(boxes, B2, "USD")).toEqual(["a-2"]);
    expect(pay([], null)).toEqual([]);
  });
  it("a branch with no warehouse or box of its own: the field is empty, says so by name, and the others are offered with their branch", () => {
    const only = [warehouses[1]];
    const html = render(<OrderForm companyId="c1" suppliers={suppliers} warehouses={only} defaultWarehouseId={defaultWarehouseId(only, branches, B2)} place={place(B2)} today="2026-12-22" canManageSuppliers={false} />);
    expect(chosen(html)).toEqual([""]);
    expect(html).toContain("لا مخزن في الثاني. اختر المخزن من القائمة.");
    expect(html).toContain("المخزن الرئيسي — الرئيسي</option>");
    const payment = render(<SupplierPaymentForm companyId="c1" suppliers={[{ id: "s1", label: "مورد", currency: "SDG" }]} boxes={[box("a-main", MAIN)]} place={place(B2)} initialItems={null} />);
    expect(chosen(payment)).toEqual([""]);
    expect(payment).toContain("لا صندوق أو بنك مناسب في الثاني. اختر من القائمة.");
    expect(payment).toContain("a-main — الرئيسي</option>");
  });
  it("a quick purchase shows its one warehouse when it is another branch's: an empty field is never hidden", () => {
    const only = [warehouses[1]];
    expect(invoice({ mode: "quick", warehouses: only, defaultWarehouseId: "", place: place(B2) })).toEqual([""]);
    expect(invoice({ mode: "quick", warehouses: only, defaultWarehouseId: "w-main" })).toEqual([]);
  });
});
