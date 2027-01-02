import { NextIntlClientProvider, createTranslator } from "next-intl";
import type { ReactNode } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { driveForm } from "@/lib/__tests__/form-driver";
import { documentPlace } from "@/lib/branch/document-default";
import { ok } from "@/lib/actions/result";
import type { ExpenseBill } from "@/types/import-expense";
import type { InvoiceOpen } from "@/types/purchases";
import type { CashBoxRef } from "@/types/sales";
import type { ApItem } from "../purchase-model";

// «سدّد المورد» pressed inside a document: that document is the one chosen and the one named in the request, never the oldest debt of the supplier.
const act = vi.hoisted(() => ({ pay: vi.fn(), debts: vi.fn(), replace: vi.fn(), aging: vi.fn() }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh() {}, push() {}, replace: act.replace }), usePathname: () => "/", useSearchParams: () => new URLSearchParams(), notFound: () => { throw new Error("notFound"); } }));
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), useLocale: () => "ar", useTranslations: (namespace?: string) => createTranslator({ locale: "ar", messages: ar, namespace: namespace as never }) }));
vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async (namespace: string) => createTranslator({ locale: "ar", messages: ar, namespace: namespace as never }) }));
vi.mock("../actions", () => ({ postSupplierPaymentAction: act.pay, supplierDebtsAction: act.debts }));
vi.mock("@/features/sales/actions", () => ({ uploadPaymentAttachmentAction: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: vi.fn() }));
vi.mock("../components/BillActions", () => ({ BillCancel: () => null, BillImageLink: () => null }));
const shell = vi.hoisted(() => ({ branches: [{ id: "b", code: "B", nameAr: "ب", isActive: true, createdAt: "2026-12-01" }], allBranches: true, can: { purchasePayment: true, costView: true } }));
vi.mock("@/app/(app)/[companyId]/purchases/purchases-ctx", () => ({ purchaseShell: async () => ({ shell, refusal: null }) }));
const { SupplierPaymentForm } = await import("../components/SupplierPaymentForm");
const { BillView } = await import("../components/BillView");
const { purchasesService } = await import("../service");
const { purchasesRepo } = await import("../repository");
const { salesService } = await import("@/features/sales/service");
const { default: PaymentPage } = await import("@/app/(app)/[companyId]/purchases/payments/new/page");

const U = (n: number) => `aaaaaaaa-0000-4000-8000-00000000000${n}`;
const OLD = U(1), NEW = U(2), BILL = U(3), OPENING = U(4), SUP = U(5), OTHER = U(6);
const debt = (over: Partial<ApItem>): ApItem => ({ kind: "invoice", invoice_id: null, credit_id: null, number: null, currency: "SDG", doc_date: "2026-12-20", due_date: "2027-01-10", owed: 1000, open: 1000, ...over });
const items = [debt({ invoice_id: OLD, number: "PUR-1", due_date: "2026-12-01" }), debt({ invoice_id: NEW, number: "PUR-2", owed: 250.5, open: 400 }), debt({ kind: "credit", credit_id: BILL, source_type: "purchase_expense", number: "IEX-1", owed: 351, open: 351 }),
  debt({ kind: "credit", credit_id: OPENING, reference: "رصيد", owed: 0, open: 70 })];
const place = documentPlace(shell.branches, null, "ar");
const box = (id: string, currency: "SDG" | "USD" = "SDG"): CashBoxRef => ({ id, name: id, kind: "cash", currency, branchId: "b" });
const suppliers = [{ id: SUP, label: "وكيل", currency: "SDG" as const }, { id: OTHER, label: "آخر", currency: "SDG" as const }];
const P = ar.purchases.pay;
type Props = Parameters<typeof SupplierPaymentForm>[0];
/** drawn once: a page is on the screen before anything is passed to it again */
const open = (over: Partial<Props> = {}) => { const f = driveForm(<SupplierPaymentForm companyId="c" suppliers={suppliers} boxes={[box("box")]} place={place} initialSupplier={SUP} initialItems={items} {...over} />); f.elements(); return f; };
/** the page read again for another address; the driver draws the wrapper once a render, where React draws it again at once */
const readAgain = (f: Driven, document?: string) => { f.reprops({ document }); f.elements(); };
type Driven = ReturnType<typeof open>;
const label = (currency = "SDG") => P.amount.replace("{currency}", currency);
const amountField = (f: Driven) => f.elements().find((e) => typeof e.props.label === "string" && (e.props.label as string).startsWith("المبلغ (") && "onChange" in e.props)!.props as { label: string; value: string };
const mode = (f: Driven) => f.elements().find((e) => e.props.name === "pay-mode")?.props as { value: string; options: { value: string }[]; onChange: (v: string) => void } | undefined;
const ticked = (f: Driven) => f.elements().filter((e) => "checked" in e.props && e.props.checked).map((e) => e.props.label);
const guarded = (f: Driven) => f.elements().find((e) => "when" in e.props)!.props.when;
const sent = () => act.pay.mock.calls.map(([b]) => b as { amount: string; supplierId: string; allocations?: unknown });
const location = { search: "", pathname: "/c/purchases/payments/new" };
vi.stubGlobal("document", { querySelector: () => null, querySelectorAll: () => [] });
vi.stubGlobal("window", { location, sessionStorage: { getItem: () => null, setItem() {}, removeItem() {}, key: () => null, length: 0 }, addEventListener() {}, removeEventListener() {} });
beforeEach(() => { vi.clearAllMocks(); vi.restoreAllMocks(); location.search = ""; act.pay.mockResolvedValue(ok({ id: "p", number: "PAY-1" })); act.debts.mockResolvedValue(null); });

describe("the form opened from a document", () => {
  it.each([["an invoice", NEW, "PUR-2", "250.50", "purchase_invoice"], ["an expense bill", BILL, "IEX-1", "351.00", "supplier_credit"]])("%s: chosen with what is still owed on it, and named in the request though an older debt stands", async (_, document, number, owed, documentType) => {
    const f = open({ document });
    expect(amountField(f).value).toBe(owed);
    expect(mode(f)!.value).toBe("pick");
    expect(ticked(f)).toEqual([expect.stringContaining(number)]);
    expect(guarded(f), "nothing of his is lost by leaving").toBe(false);
    await f.submit();
    expect(sent()).toMatchObject([{ supplierId: SUP, amount: owed, allocations: [{ documentType, documentId: document, amount: owed }] }]);
  });
  it("the choice stays his: the oldest first, another debt, another amount, another supplier", async () => {
    const f = open({ document: NEW });
    mode(f)!.onChange("auto");
    await f.submit();
    expect(sent()[0]).not.toHaveProperty("allocations");
    const g = open({ document: NEW });
    g.change(amountField(g).label, "100");
    expect(guarded(g)).toBe(true);
    const h = open({ document: NEW });
    h.change(P.supplier, OTHER, "value");
    expect([ticked(h), mode(h)!.value, amountField(h).value]).toEqual([[], "auto", ""]);
  });
  it("a part of it, and a discount: what is paid on it follows, until its own line is edited", async () => {
    const f = open({ document: NEW });
    const line = () => f.elements().filter((e) => typeof e.props.label === "string" && (e.props.label as string).startsWith("يُسدّد من"))[0].props as { value: string; onChange: (e: unknown) => void };
    f.change(amountField(f).label, "١٠٠");
    expect(line().value).toBe("100.00");
    f.change(P.discount.replace("{currency}", "SDG"), "10");
    expect(line().value).toBe("110.00");
    await f.submit();
    expect(sent()).toMatchObject([{ amount: "100", discountEarned: "10", allocations: [{ documentId: NEW, amount: "110.00" }] }]);
    const g = open({ document: NEW });
    g.change(amountField(g).label, "900"); // above what it owes: the rest is his to place
    expect(g.elements().filter((e) => e.props.value === "250.50")).toHaveLength(1);
    const h = open({ document: NEW });
    h.change(h.elements().find((e) => typeof e.props.label === "string" && (e.props.label as string).startsWith("يُسدّد من"))!.props.label as string, "50");
    h.change(amountField(h).label, "200");
    expect(h.elements().filter((e) => e.props.value === "50")).toHaveLength(1);
  });
  it("recorded: the next payment on this page is no longer the document's, and its address says so", async () => {
    location.search = `?supplier=${SUP}&at=b&debt=${NEW}&branch=b`;
    const f = open({ document: NEW });
    await f.submit();
    expect(act.replace).toHaveBeenCalledWith(`/c/purchases/payments/new?supplier=${SUP}&branch=b`, { scroll: false });
    f.change(amountField(f).label, "7");
    readAgain(f); // the page read again without it: what is typed by now stays
    expect([amountField(f).value, mode(f)!.value, ticked(f)]).toEqual(["7", "auto", []]);
  });
  it("the kept page opened from another document, or from elsewhere, opens on that", () => {
    const f = open({ document: NEW });
    readAgain(f, BILL);
    expect([amountField(f).value, ticked(f).length]).toEqual(["351.00", 1]);
    readAgain(f);
    expect([amountField(f).value, mode(f)!.value]).toEqual(["", "auto"]);
  });
  it("after a payment, the same document again is chosen again", async () => {
    const f = open({ document: NEW });
    await f.submit();
    readAgain(f);
    readAgain(f, NEW);
    expect([amountField(f).value, mode(f)!.value]).toEqual(["250.50", "pick"]);
  });
});

describe("the page kept alive is read again: what is owed on the document changed meanwhile", () => {
  const now = (owed: number | null, list = items) => list.flatMap((d) => (d.invoice_id !== NEW ? [d] : owed === null ? [] : [{ ...d, owed }]));
  const again = (f: Driven, list: ApItem[] | null) => { f.reprops({ initialItems: list }); f.elements(); };
  const notice = (f: Driven) => f.elements().find((e) => e.props["data-testid"] === "debt-refreshed")?.props.children as string | undefined;
  const rowSays = (f: Driven) => (f.elements().find((e) => "rows" in e.props)!.props.rows as ApItem[]).find((d) => d.invoice_id === NEW)?.owed;
  it("the amount filled in follows, and the form says so; what was written beside it stays", async () => {
    const f = open({ document: NEW });
    f.change(P.reference, "BK-1");
    again(f, now(150.5));
    expect([amountField(f).value, rowSays(f), f.value(P.reference)]).toEqual(["150.50", 150.5, "BK-1"]);
    expect(notice(f)).toMatch(/250\.50.*150\.50/);
    await f.submit();
    expect(sent()).toMatchObject([{ amount: "150.50", allocations: [{ documentId: NEW, amount: "150.50" }] }]);
  });
  it("read again with the same figures: nothing is said, nothing moves", () => {
    const f = open({ document: NEW });
    f.change(amountField(f).label, "100");
    again(f, now(250.5));
    expect([amountField(f).value, notice(f)]).toEqual(["100", undefined]);
  });
  it("an amount he typed is never replaced: it is said, and refused while it is above what is left", async () => {
    const f = open({ document: NEW });
    f.change(amountField(f).label, "200");
    again(f, now(150.5));
    expect([amountField(f).value, rowSays(f)]).toEqual(["200", 150.5]);
    expect(notice(f)).toMatch(/250\.50.*150\.50/);
    await f.submit();
    expect(sent()).toEqual([]);
    f.change(amountField(f).label, "150"); // its line follows again
    await f.submit();
    expect(sent()).toMatchObject([{ amount: "150", allocations: [{ documentId: NEW, amount: "150.00" }] }]);
  });
  it("nothing is left on it: nothing chosen, no amount, and it is said; the next one is not sent to an older debt unasked", async () => {
    const f = open({ document: NEW });
    f.change(amountField(f).label, "200");
    again(f, now(null));
    expect([amountField(f).value, mode(f)!.value, ticked(f), notice(f)]).toEqual(["", "auto", [], P.debtGone]);
    await f.submit();
    expect(sent()).toEqual([]);
  });
  it("the debts could not be read again: an old figure does not stay filled in", () => {
    const f = open({ document: NEW });
    again(f, null);
    expect([amountField(f).value, mode(f)!.value]).toEqual(["", "auto"]);
    again(f, now(150.5));
    expect([amountField(f).value, ticked(f).length]).toEqual(["150.50", 1]);
  });
  it("an answer that was lost, then the page read again: the same press is the same request", async () => {
    const f = open({ document: NEW });
    f.change(amountField(f).label, "100");
    act.pay.mockResolvedValueOnce(undefined);
    await f.submit();
    again(f, now(150.5)); // it was recorded
    await f.submit();
    const [a, b] = act.pay.mock.calls.map(([x]) => x);
    expect(b).toEqual(a);
  });
  it("just paid: the page read again says nothing of a change", async () => {
    const f = open({ document: NEW });
    f.change(amountField(f).label, "100");
    await f.submit();
    f.reprops({ document: undefined });
    again(f, now(150.5));
    expect([amountField(f).value, mode(f)!.value, notice(f), rowSays(f)]).toEqual(["", "auto", undefined, 150.5]);
  });
  it("opened from elsewhere: the row is the new one too, the amount and the request as they were", async () => {
    const f = open();
    f.change(amountField(f).label, "10");
    again(f, now(150.5));
    expect([rowSays(f), amountField(f).value, notice(f)]).toEqual([150.5, "10", undefined]);
    await f.submit();
    expect(sent()[0]).not.toHaveProperty("allocations");
  });
});

describe("a debt with a fraction of a cent", () => {
  const list = items.map((d) => (d.invoice_id === NEW ? { ...d, owed: "99.9999", open: "99.9999" } : d));
  it("the amount is never above what is owed", async () => {
    const f = open({ document: NEW, initialItems: list });
    expect(amountField(f).value).toBe("99.99");
    await f.submit();
    expect(sent()).toMatchObject([{ amount: "99.99", allocations: [{ amount: "99.99" }] }]);
    const g = open({ document: NEW, initialItems: list });
    g.change(amountField(g).label, "100");
    await g.submit();
    expect(sent()[1]).toMatchObject({ amount: "100", allocations: [{ amount: "99.99" }] });
    expect(mode(open({ document: NEW, initialItems: list.map((d) => ({ ...d, owed: "0.009" })) }))!.value).toBe("auto");
  });
});

describe("opened from elsewhere, or naming what is not among his open debts: as it was", () => {
  it.each([["nothing named", undefined, items], ["not among them", OTHER, items], ["nothing left on it", OPENING, items], ["debts not read", NEW, null], ["no debts", NEW, []]] as const)("%s", async (_, document, list) => {
    const f = open({ document, initialItems: list as ApItem[] | null });
    expect([amountField(f), mode(f)!.value, ticked(f), guarded(f)]).toMatchObject([{ value: "", label: label() }, "auto", [], false]);
    expect(f.elements().filter((e) => e.props.error).map((e) => e.props.error)).toEqual([]);
    expect(act.debts).not.toHaveBeenCalled();
    f.change(label(), "10");
    await f.submit();
    expect(sent()[0]).not.toHaveProperty("allocations");
  });
});

describe("a dollar supplier", () => {
  const usd = { suppliers: [{ id: SUP, label: "وكيل", currency: "USD" as const }], initialItems: items.map((d) => ({ ...d, currency: "USD" as const })), document: NEW };
  it("from a dollar box: his currency, the amount owed", () => {
    expect(amountField(open({ ...usd, boxes: [box("usd", "USD"), box("sdg")] }))).toMatchObject({ value: "250.50", label: label("USD") });
  });
  it("from a pound box: dollars are never offered as pounds, and the document is still the one named; the server's figure is offered", async () => {
    const f = open({ ...usd, boxes: [box("sdg")] });
    expect([amountField(f).value, mode(f)!.value, mode(f)!.options.map((o) => o.value), ticked(f).length]).toEqual(["", "pick", ["auto", "pick"], 1]);
    for (const [typed, field, code] of [["100", "allocations", "exceeds_amount"], ["900000", "amount", "not_fully_allocated"]]) {
      act.pay.mockResolvedValueOnce({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field, code, expected: 651300, rule: "invoices_only" }] } });
      f.change(amountField(f).label, typed);
      await f.submit();
      const use = f.elements().find((e) => e.props.children === P.useExpected.replace("{amount}", "651300"))!;
      (use.props.onClick as () => void)();
      expect(amountField(f).value).toBe("651300");
    }
    await f.submit();
    expect(sent().map((s) => s.allocations)).toEqual(Array(3).fill([{ documentType: "purchase_invoice", documentId: NEW, amount: "250.50" }]));
  });
  it("another box: the filled amount goes with its currency and comes back with it; what he typed stays", () => {
    const f = open({ ...usd, boxes: [box("usd", "USD"), box("sdg")] });
    f.change(P.box, "sdg");
    expect(amountField(f).value).toBe("");
    f.change(P.box, "usd");
    expect(amountField(f).value).toBe("250.50");
    f.change(amountField(f).label, "90");
    mode(f)!.onChange("account");
    f.change(P.box, "sdg");
    expect([amountField(f).value, mode(f)!.value]).toEqual(["90", "pick"]);
  });
  it("the shell's branch changed under it: the box of the filled amount stays", () => {
    const f = open({ ...usd, boxes: [box("usd", "USD")] });
    f.reprops({ boxes: [box("sdg"), { ...box("usd", "USD"), branchId: "z" }] });
    expect(f.value(P.box)).toBe("usd");
  });
  it("opened from elsewhere, a pound box still asks for nothing but the amount", () => {
    const f = open({ ...usd, document: undefined, boxes: [box("sdg")] });
    expect([mode(f), ticked(f)]).toEqual([undefined, []]);
  });
});

describe("the way there", () => {
  const bill = { id: U(9), number: "IEX-1", status: "posted", branchId: "b", supplierId: SUP, supplierName: "وكيل", supplierTermsDays: null, account: { code: "5123", nameAr: "نولون", nameEn: null }, currency: "SDG", amount: 300, tax: 51, exchangeRate: 1, amountBase: 300, taxBase: 51,
    date: "2026-12-20", documentDate: null, dueDate: null, knownDueDate: null, reference: null, description: null, hasAttachment: false, entryId: "e", cancelDate: null, cancelReason: null, cancelRequestId: null, payments: null } as ExpenseBill;
  const links = async (owed: InvoiceOpen) => {
    const html = renderToStaticMarkup(<NextIntlClientProvider locale="ar" messages={ar} timeZone="UTC">{await BillView({ companyId: "c", branch: null, bill, owed, spread: null, userId: null, can: { post: false, pay: true, payments: true, journals: false } })}</NextIntlClientProvider>);
    return [...html.matchAll(/href="([^"]*payments\/new[^"]*)"/g)].map((m) => m[1].replaceAll("&amp;", "&"));
  };
  const aging = (data: object) => vi.spyOn(purchasesRepo, "apAging").mockResolvedValue(ok(data) as never);
  it("the bill's page names the bill as the payment does, also for a member of some branches; no figure is added for him", async () => {
    aging({ rows: [{ items }], branch_scoped: false });
    const all = await purchasesService.billOpen("c", bill);
    expect(await links(all)).toEqual([`/c/purchases/payments/new?supplier=${SUP}&at=b&debt=${BILL}`]);
    aging({ rows: [{ items }], branch_scoped: true });
    const some = await purchasesService.billOpen("c", bill);
    expect(some).toEqual({ state: "none", debt: BILL });
    expect(await links(some)).toEqual([`/c/purchases/payments/new?supplier=${SUP}&at=b&debt=${BILL}`]);
  });
  it("what is owed on it was not read: the button as it was; paid: no button", async () => {
    expect(await links({ state: "unknown" })).toEqual([`/c/purchases/payments/new?supplier=${SUP}&at=b`]);
    aging({ rows: [], branch_scoped: false });
    expect(await links(await purchasesService.billOpen("c", bill))).toEqual([]);
  });

  /** what the page hands the form for an address */
  async function given(sp: Record<string, string | string[]>) {
    vi.spyOn(purchasesService, "suppliers").mockResolvedValue([{ id: SUP, name: "وكيل", currency: "SDG", isActive: true }] as never);
    vi.spyOn(purchasesService, "apAging").mockResolvedValue({ rows: [] } as never);
    vi.spyOn(purchasesService, "supplierBanks").mockResolvedValue(new Map() as never);
    vi.spyOn(purchasesService, "companyZone").mockResolvedValue("Africa/Khartoum" as never);
    vi.spyOn(salesService, "cashBoxes").mockResolvedValue([] as never);
    const read = vi.spyOn(purchasesService, "supplierDebts").mockResolvedValue(ok({ row: null, items, branchScoped: false }) as never);
    const page = PaymentPage({ params: Promise.resolve({ companyId: "c" }), searchParams: Promise.resolve(sp) } as never) as { props: { children: { type: (p: unknown) => Promise<ReactNode>; props: unknown } } };
    const inner = page.props.children;
    const drawn = await inner.type(inner.props) as { props: { children: { type: unknown; props: Props }[] } };
    return { props: drawn.props.children.find((c) => c?.type === SupplierPaymentForm)!.props, reads: read.mock.calls };
  }
  it("the page hands on a uuid only, and reads nothing by it", async () => {
    const was = await given({ supplier: SUP });
    expect(was.props.document).toBeUndefined();
    const named = await given({ supplier: SUP, debt: NEW });
    expect([named.props.document, named.reads]).toEqual([NEW, was.reads]);
    for (const debt of ["x", "", `${NEW}'`, [NEW, OLD]]) expect((await given({ supplier: SUP, debt })).props.document).toBeUndefined();
  });
});
