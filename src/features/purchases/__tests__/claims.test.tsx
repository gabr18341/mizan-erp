import { NextIntlClientProvider, createTranslator } from "next-intl";
import { useState } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { errorMessage, fieldMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { fail, ok } from "@/lib/actions/result";
import { documentPlace } from "@/lib/branch/document-default";
import { driveForm } from "@/lib/__tests__/form-driver";
import { keepClaim, readClaim } from "@/lib/purchases/pending-claim";
import type { ClaimRow } from "@/types/claims";
import type { PurchaseInvoiceDetail, ReceivedBatch, SupplierRow } from "@/types/purchases";

const act = vi.hoisted(() => ({ send: vi.fn(), success: vi.fn(), warning: vi.fn() }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("../actions", () => ({ postClaimAction: act.send, settleClaimAction: act.send, cancelClaimAction: act.send, cancelSettlementAction: act.send, postPurchaseReturnAction: vi.fn(), itemFlagsAction: vi.fn(), itemBatchesAction: vi.fn() }));
vi.mock("@/lib/hooks/useNotify", () => ({ useNotify: () => ({ success: act.success, warning: act.warning }), ofThisPage: (id: string, label: string) => ({ id, label }) }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: vi.fn() }));
const { claimPayload, claimSettlePayload, returnPayload } = await import("../service");
const { claimSchema, returnSchema } = await import("../schemas");
const { claimErrorsOf } = await import("../components/claim-errors");
const { purchaseErrorsOf } = await import("../components/purchase-errors");
const { arrivedForReturn, returnableQty, returnedLine } = await import("../purchase-model");
const { ReturnForm } = await import("../components/ReturnForm");
const { useClaimRequests } = await import("../components/ClaimButtons");
const dialogs = await import("../components/ClaimDialogs");
// the tab: what is kept there outlives the page
const tab = new Map<string, string>();
vi.stubGlobal("window", { location: { search: "", pathname: "/c" }, sessionStorage: { getItem: (k: string) => tab.get(k) ?? null, setItem: (k: string, v: string) => { tab.set(k, v); }, removeItem: (k: string) => { tab.delete(k); } } });
const place = { companyId: "c", invoiceId: "inv", claimId: null, what: "new" as const, userId: "me" }, page: { known: Record<string, string> } = { known: {} };
// the page holds a dialog's requests; the driver runs one component, so the two are one here
const held = <P extends { requests: ReturnType<typeof useClaimRequests> }>(Dialog: (p: P) => React.ReactElement) => function Held(p: Omit<P, "requests">) {
  const requests = useClaimRequests(place, page.known);
  const [drawn, setDrawn] = useState(false);
  if (!drawn) { setDrawn(true); return <></>; } // a dialog is fetched at a press: after the page has looked in the tab
  return Dialog({ ...p, requests } as P);
};
const CloseRestDialog = held(dialogs.CloseRestDialog), UndoDialog = held(dialogs.UndoDialog), SettleDialog = held(dialogs.SettleDialog);
const { claimAge } = await import("../components/ClaimsView");

const U = (n: number) => `aaaaaaaa-0000-4000-8000-00000000000${n}`;
const langs = [["ar", ar], ["en", en]] as const;
const of = (l: "ar" | "en", namespace: string) => createTranslator({ locale: l, messages: (l === "ar" ? ar : en) as typeof ar, namespace: namespace as never }) as unknown as ErrorsTranslator;

describe("the payloads", () => {
  it("a return names the batch only when the page said one: an older page's line goes as it always did", () => {
    const sent = (line: object) => returnPayload(returnSchema.parse({ companyId: U(1), requestId: U(2), kind: "goods", invoiceId: U(3), lines: [line] })) as { lines: object[] };
    expect(sent({ originalLineId: U(4), qty: "2" }).lines[0]).toEqual({ original_line_id: U(4), qty: 2 });
    expect(sent({ originalLineId: U(4), qty: "2", batchId: U(5) }).lines[0]).toEqual({ original_line_id: U(4), qty: 2, batch_id: U(5) });
  });
  it("a claim says no day and no reference it was not given; a reference is of his answer alone", () => {
    const base = { companyId: U(1), requestId: U(2), invoiceId: U(3), lines: [{ invoiceLineId: U(4), unitId: U(5), qty: "٣", reason: "missing" }] };
    const open = claimSchema.omit({ companyId: true }).parse({ ...base, outcome: "open", supplierRef: "X" });
    expect(claimPayload(open)).toEqual({ request_id: U(2), invoice_id: U(3), outcome: "open", lines: [{ invoice_line_id: U(4), unit_id: U(5), qty: 3, reason: "missing" }] });
    expect(claimPayload({ ...open, outcome: "accepted" })).toMatchObject({ outcome: "accepted", supplier_ref: "X" });
    expect(claimSettlePayload({ requestId: U(2), claimId: U(6), outcome: "rejected", amount: "10.50", supplierRef: undefined })).toEqual({ request_id: U(2), claim_id: U(6), outcome: "rejected", amount: 10.5 });
    expect(claimSchema.safeParse({ ...base, outcome: "open", lines: [] }).success).toBe(false);
  });
  it("the freight is a key only when it is asked for: a request without it is the one of before, to the letter", () => {
    const base = { companyId: U(1), requestId: U(2), invoiceId: U(3), outcome: "open", lines: [{ invoiceLineId: U(4), unitId: U(5), qty: "3", reason: "missing" }] };
    expect(claimPayload(claimSchema.omit({ companyId: true }).parse({ ...base, includesExpenses: true }))).toMatchObject({ includes_expenses: true });
    expect(Object.keys(claimPayload(claimSchema.omit({ companyId: true }).parse(base)) as object)).toEqual(["request_id", "invoice_id", "outcome", "lines"]);
    expect(claimSchema.safeParse({ ...base, includesExpenses: false }).success).toBe(false);
  });
});

const line = (id: string, over: object = {}) => ({ id, lineNo: 1, itemId: `i-${id}`, itemCode: id, itemName: `صنف ${id}`, unitId: "u", unitName: "كرتونة", qty: 10, factor: 12, baseQty: 120, unitCost: 5, discount: 0, lineTotal: 50, taxId: null, batchNo: null,
  expiryDate: null, orderLineId: null, trackBatches: false, warehouseId: "w1", warehouseName: "المعرض", ...over });
const batch = (lineId: string, batchId: string | null, received: number, returned = 0): ReceivedBatch => ({ lineId, batchId, batchNo: batchId ? `ت-${batchId}` : null, expiry: null, received, returned });

describe("a return of a purchase received by notes", () => {
  const inv = { lines: [line("A"), line("B"), line("C")] };
  const seen = arrivedForReturn(inv, [batch("A", "b1", 36, 12), batch("A", "b2", 24), batch("B", null, 60)]);
  it("a row for each batch that arrived, with what arrived of it; what did not arrive is on none", () => {
    expect(seen.lines.map((l) => [l.id, l.qty, l.batchNo, returnableQty(l, seen.returnedBase)])).toEqual([["A:b1", 3, "ت-b1", 2], ["A:b2", 2, "ت-b2", 2], ["B", 5, null, 5]]);
  });
  it("a row sends its line and its batch", () => {
    expect(returnedLine("A:b1")).toEqual({ originalLineId: "A", batchId: "b1" });
    expect(returnedLine("B")).toEqual({ originalLineId: "B" });
  });
  const html = (lines: object[], receiptMode: string) => renderToStaticMarkup(<NextIntlClientProvider locale="ar" messages={ar} timeZone="Africa/Khartoum">
    <ReturnForm companyId="c1" kind="goods" suppliers={[{ id: "s1", name: "مورد", currency: "SDG" }] as unknown as SupplierRow[]} taxes={[]} warehouses={[]} defaultWarehouseId="w1" defaultBranchId={null} branches={[]} place={documentPlace([], null, "ar")}
      invoice={{ id: "d", number: "PUR-1", status: "posted", receiptMode, supplierId: "s1", currency: "SDG", lines, returnedBase: seen.returnedBase } as unknown as PurchaseInvoiceDetail} /></NextIntlClientProvider>);
  it("the form shows both batches and says that only what arrived goes back; with nothing arrived, where the rest is closed", () => {
    expect(html(seen.lines, "later")).toContain("ت-b1"); expect(html(seen.lines, "later")).toContain("ت-b2");
    expect(html(seen.lines, "later")).toContain(ar.purchases.returns.onlyArrived);
    expect(html([], "later")).toContain(ar.purchases.returns.noneArrived);
    expect(html([line("A")], "immediate")).not.toContain(ar.purchases.returns.onlyArrived);
  });
});

const vf = (...errors: object[]) => fail("VALIDATION_FAILED", { errors });
/** Every refusal of the four calls of claims, as the database gives it. */
const REFUSALS = [
  ...["not_posted", "not_later"].map((code) => vf({ field: "invoice_id", code, status: "cancelled" })),
  ...["invalid", "future"].map((code) => vf({ field: "claim_date", code })), vf({ field: "claim_date", code: "before_invoice", invoice_date: "2027-01-02" }),
  vf({ field: "claim_date", code: "before_receipt", note_date: "2027-01-03", number: "GRN-1" }), ...["expense", "reversal", "cost", "of_tomorrow"].map((what) => vf({ field: "claim_date", code: "before_cost_change", date: "2027-01-03", what })),
  ...["invalid", "too_many_lines"].map((code) => vf({ field: "lines", code, max: 200 })), vf({ line: 1, field: "lines", code: "duplicate" }),
  ...["not_found", "invalid"].flatMap((code) => [vf({ line: 1, field: "invoice_line_id", code }), vf({ line: 1, field: "unit_id", code })]),
  ...["invalid", "fraction_not_allowed"].map((code) => vf({ line: 1, field: "qty", code })), vf({ line: 1, field: "qty", code: "exceeds_remaining", ordered: 10, received: 4, short: 1, remaining: 5 }), vf({ line: 1, field: "reason", code: "invalid" }),
  ...["import_only", "invalid", "unknown"].map((code) => vf({ field: "includes_expenses", code })),
  vf({ field: "total", code: "exceeds_invoice", max: 500 }), vf({ field: "outcome", code: "invalid" }), vf({ field: "supplier_ref", code: "too_long", max: 60 }), vf({ field: "supplier_ref", code: "not_allowed" }), vf({ field: "notes", code: "too_long", max: 400 }),
  vf({ field: "claim_id", code: "not_open", status: "settled" }), vf({ field: "settle_date", code: "before_cancel", date: "2027-01-05" }), vf({ field: "amount", code: "invalid" }), vf({ field: "amount", code: "exceeds_open", open: 120.5 }),
  ...["invalid", "future"].map((code) => vf({ field: "settle_date", code })), vf({ field: "settle_date", code: "before_claim", claim_date: "2027-01-04" }), ...["required", "too_long"].map((code) => vf({ field: "reason", code, max: 400 })),
  ...["claim_settled", "not_last", "branch_inactive", "warehouse_inactive", "own_transit", "item_changed"].map((reason) => fail("IN_USE", { reason, item_id: "i1", line_no: 2 })), fail("IN_USE", { reason: "has_settlements", numbers: ["RV-1", "RV-2"] }),
  ...["claim", "return", "price_credit"].map((type) => fail("IN_USE", { reason: "later_event", number: "DOC-9", type })), fail("DOCUMENT_NOT_DRAFT", { status: "cancelled" }), fail("PERIOD_CLOSED", {}),
  fail("INSUFFICIENT_PERMISSION", { permission: "purchases.return.post" }), fail("DUPLICATE", { field: "request_id" }),
];
describe.each(langs)("the refusals of a claim (%s)", (l) => {
  const say = (r: ReturnType<typeof fail>, shown: string[] = []) => claimErrorsOf(of(l, "purchases.claims.errors"), of(l, "purchases.errors"), of(l, "errors"), r, { currency: "SDG", shown, item: (id) => (id === "i1" ? "سكر" : undefined), anyItem: "—" });
  const words = (r: ReturnType<typeof fail>) => { const e = say(r); return [e.form, ...Object.values(e.fields), ...Object.values(e.lines)].filter((x) => x && x !== of(l, "errors")("VALIDATION_FAILED")).join(" "); };
  it("each has a sentence of its own, whole: no code, no key, no empty place", () => {
    const general = [of(l, "errors")("UNKNOWN"), of(l, "errors")("fields.invalid" as never)];
    for (const r of REFUSALS) {
      const text = words(r), what = JSON.stringify(r);
      expect(text, what).not.toBe("");
      expect(text, what).not.toMatch(/[{}]|purchases\.|errors\.|undefined|NaN|_/);
      expect(general, what).not.toContain(text);
    }
  });
  it("with the figures, the documents and the item of the refusal", () => {
    expect(words(vf({ line: 2, field: "qty", code: "exceeds_remaining", remaining: 5 }))).toContain("5");
    expect(say(vf({ line: 2, field: "qty", code: "exceeds_remaining", remaining: 5 })).lines[2]).toBeTruthy();
    expect(words(vf({ field: "claim_date", code: "before_receipt", note_date: "2027-01-03", number: "GRN-1" }))).toMatch(/03\/01\/2027.*GRN-1/);
    expect(words(fail("IN_USE", { reason: "has_settlements", numbers: ["RV-1", "RV-2"] }))).toContain("RV-1, RV-2");
    expect(words(fail("IN_USE", { reason: "own_transit", item_id: "i1" }))).toContain("سكر");
    expect(words(fail("IN_USE", { reason: "later_event", number: "DOC-9", type: "claim" }))).toContain("DOC-9");
  });
  it("at its field where the dialog has it; beside one with a sentence only the purchase forms have, both are said", () => {
    const e = say(vf({ field: "amount", code: "exceeds_open", open: 5 }, { field: "total", code: "exceeds_invoice", max: 7 }), ["amount"]);
    expect(e.fields.amount).toBeTruthy();
    expect(e.form).toMatch(/7/);
  });
});

describe("the new refusals of the calls an older page knows", () => {
  const NEW = [
    ["exceeds_received", { line: 1, received: 5, returned: 2, returnable: 3 }], ["before_receipt", { note_date: "2027-01-03", number: "GRN-1" }], ["batch_not_received", { line: 1, batch_id: "b" }], ["before_cost_change", { date: "2027-01-04", what: "reversal" }],
    ["has_claims", { number: "CLM-1", settled: false }], ["has_claims", { number: "CLM-1", settled: true }],
  ] as const;
  it.each(langs)("each reason has its own sentence, with its figures (%s)", (l) => {
    const texts = NEW.map(([reason, more]) => { const e = purchaseErrorsOf(of(l, "purchases.errors"), of(l, "errors"), vf({ field: "lines", code: "stale", reason, ...more })); return e.lines[1] ?? e.form ?? ""; });
    expect(new Set(texts).size).toBe(6);
    for (const t of texts) { expect(t).not.toMatch(/[{}]|_/); expect(t).not.toBe((l === "ar" ? ar : en).purchases.errors.lines.stale); }
    expect(texts[0]).toMatch(/5.*2.*3/); expect(texts[1]).toMatch(/03\/01\/2027.*GRN-1/); expect(texts[3]).toContain("04/01/2027"); expect(texts[4]).toContain("CLM-1");
  });
  it("a page from before them, which has no sentence for the reason, says to refresh", () => {
    // the messages of main 10026fe6 have none of these keys: its mapping goes on to the word it knows
    const old = structuredClone(ar) as typeof ar;
    for (const k of Object.keys(old.purchases.errors.lines)) if (/exceeds_received|before_receipt|before_cost_change|batch_not_received|has_claims/.test(k)) delete (old.purchases.errors.lines as Record<string, string>)[k];
    const t = (namespace: string) => createTranslator({ locale: "ar", messages: old, namespace: namespace as never }) as unknown as ErrorsTranslator;
    for (const [reason, more] of NEW) {
      const e = purchaseErrorsOf(t("purchases.errors"), t("errors"), vf({ field: "lines", code: "stale", reason, ...more }));
      expect(e.lines[1] ?? e.form).toBe(ar.purchases.errors.lines.stale);
    }
    expect(fieldMessage(of("ar", "errors"), "lines", "stale")).toContain("حدّث الصفحة");
  });
  it.each(langs)("a branch with an open claim names it (%s)", (l) => {
    expect(errorMessage(of(l, "errors"), fail("IN_USE", { field: "is_active", reason: "open_documents", kind: "claim_open", documents: ["CLM-4"] }))).toMatch(/CLM-4.*(سوِّها أو ألغِها أولاً|settle it or cancel it first)/);
  });
  it("a date refused after a cancel says only what is known: an earlier answer, not the last one; a claim's cancel may have moved a quantity alone, on another item of the invoice", () => {
    const said = (l: "ar" | "en") => [of(l, "purchases.claims.errors")("settle_date.before_cancel" as never, { date: "05/01/2027" }), of(l, "purchases.claims.errors")("claim_date.before_cost_change" as never, { what: "cost", date: "05/01/2027" }),
      of(l, "purchases.errors")("lines.stale_before_cost_change", { what: "cost", date: "05/01/2027" })];
    expect(said("ar")).toEqual(["أُلغيت تسوية سابقة لهذه المطالبة في 05/01/2027: اجعل التاريخ ذلك اليوم أو بعده.", "تغيّرت الكمية المنتظرة من هذه البضاعة أو تكلفتها في 05/01/2027: اجعل التاريخ ذلك اليوم أو بعده.",
      "تغيّرت كمية أو تكلفة على هذه الفاتورة في 05/01/2027: اجعل التاريخ ذلك اليوم أو بعده."]);
    expect(said("en")).toEqual(["An earlier settlement of this claim was cancelled on 05/01/2027: use that day or a later one.", "The awaited quantity or the cost of these goods changed on 05/01/2027: use that day or a later one.",
      "A quantity or a cost on this invoice changed on 05/01/2027: use that day or a later one."]);
  });
  it("the storekeeper's sentence of a changed cost names no claim, whatever the reason", () => {
    for (const [l, m] of langs) {
      const text = m.inventory.receipts.errors.note_date.before_cost_change;
      expect(text).not.toMatch(/مطالبة|claim/i);
      for (const what of ["cost", "claim", "of_tomorrow"]) expect(of(l, "inventory.receipts.errors")("note_date.before_cost_change", { what, date: "03/01/2027" })).toMatch(/^(تغيّرت الكمية المنتظرة من هذه البضاعة أو تكلفتها|The awaited quantity or the cost of these goods changed) /);
    }
  });
});

const claim: ClaimRow = { id: "k", number: "CLM-1", status: "open", branchId: "b", supplierId: "s", supplierName: "مورد", invoiceId: "inv", invoiceNumber: "PUR-1", date: "2027-01-02", currency: "SDG", amount: 100, tax: 0, open: 100, openTax: 0, freight: 0, openFreight: 0, lastSettlement: null, requests: [] };
vi.mock("next-intl", async (real) => {
  const lib = await real<typeof import("next-intl")>();
  return { ...lib, useTranslations: (namespace: string) => (globalThis as { driven?: boolean }).driven ? lib.createTranslator({ locale: "ar", messages: ar, namespace: namespace as never }) : lib.useTranslations(namespace as never) };
});
describe("a claim dialog whose answer was lost", () => {
  beforeEach(() => { tab.clear(); page.known = {}; act.send.mockReset(); act.success.mockReset(); act.warning.mockReset(); (globalThis as { driven?: boolean }).driven = true; return () => { (globalThis as { driven?: boolean }).driven = false; }; });
  const lines = [{ lineId: "A", itemName: "سكر", unitId: "u", unitName: "كيلو", open: 5 }, { lineId: "B", itemName: "أرز", unitId: "u", unitName: "كيلو", open: 3 }];
  const shared = { companyId: "c", invoice: { id: "inv", currency: "SDG" as const }, onClose: () => {}, onDone: () => {} };
  const error = (f: ReturnType<typeof driveForm>) => f.elements().map((e) => e.props.error).find((x) => typeof x === "string");
  it("closed and opened again, with the page read again meanwhile: the same request, whole; then a new one", async () => {
    const f = driveForm(<CloseRestDialog {...shared} lines={lines} open />);
    act.send.mockRejectedValueOnce(new Error("Failed to fetch"));
    await f.submit();
    expect(error(f)).toBe(ar.purchases.claims.lost);
    f.reprops({ open: false });
    f.reprops({ open: true, lines: [{ ...lines[1], open: 1 }] });
    act.send.mockResolvedValueOnce(ok({ id: "k", number: "CLM-1", replayed: true }));
    await f.submit();
    expect(act.send.mock.calls[1][0]).toEqual(act.send.mock.calls[0][0]);
    expect(act.success).toHaveBeenCalledTimes(1);
    act.send.mockResolvedValueOnce(ok({ id: "k2", number: "CLM-2" }));
    await f.submit();
    expect(act.send.mock.calls[2][0].requestId).not.toBe(act.send.mock.calls[0][0].requestId);
    expect(act.send.mock.calls[2][0].lines).toEqual([{ invoiceLineId: "B", unitId: "u", qty: "1", reason: "missing" }]);
  });
  it("more than is left, or nothing at all, is said before it is sent; 0 leaves an item awaited", async () => {
    const f = driveForm(<CloseRestDialog {...shared} lines={lines} open />);
    f.change(ar.purchases.claims.qtyOf.replace("{item}", "سكر"), "6");
    await f.submit();
    f.change(ar.purchases.claims.qtyOf.replace("{item}", "سكر"), "0"); f.change(ar.purchases.claims.qtyOf.replace("{item}", "أرز"), "");
    await f.submit();
    expect(act.send).not.toHaveBeenCalled();
    expect(error(f)).toBe(ar.purchases.claims.errors.lines.invalid);
    f.change(ar.purchases.claims.qtyOf.replace("{item}", "أرز"), "٢");
    act.send.mockResolvedValueOnce(ok({ id: "k", number: "CLM-1" }, [{ code: "ORDER_STILL_OPEN", detail: { code: "ORDER_STILL_OPEN", detail: { order_id: "o", number: "PO-3" } } }]));
    await f.submit();
    expect(act.send.mock.calls[0][0].lines).toEqual([{ invoiceLineId: "B", unitId: "u", qty: "2", reason: "missing" }]);
    expect(act.warning.mock.calls[0][0]).toContain("PO-3");
  });
  it("the server had no answer from the database: as lost as none; then the session is over: still said, and the same request goes after the sign-in", async () => {
    const f = driveForm(<CloseRestDialog {...shared} lines={lines} open />);
    const warned = () => f.elements().some((e) => e.props.tone === "warning" && e.props.children === ar.purchases.claims.lost);
    act.send.mockResolvedValueOnce(fail("UNKNOWN"));
    await f.submit();
    expect(error(f)).toBe(ar.purchases.claims.lost);
    act.send.mockResolvedValueOnce(fail("NOT_AUTHENTICATED"));
    await f.submit();
    expect(error(f)).not.toBe(ar.purchases.claims.lost);
    expect(warned()).toBe(true);
    f.reprops({ lines: [{ ...lines[1], open: 1 }] }); // read again meanwhile: what was sent stays
    act.send.mockResolvedValueOnce(ok({ id: "k", number: "CLM-1", replayed: true }));
    await f.submit();
    expect(act.send.mock.calls[2][0]).toEqual(act.send.mock.calls[0][0]);
    expect(warned()).toBe(false);
  });
  it("a first press refused for want of a session recorded nothing, and nothing else is said", async () => {
    const f = driveForm(<CloseRestDialog {...shared} lines={lines} open />);
    act.send.mockResolvedValueOnce(fail("NOT_AUTHENTICATED"));
    await f.submit();
    expect(f.elements().some((e) => e.props.children === ar.purchases.claims.lost)).toBe(false);
  });
  it("the page reloaded: the same request, whole, whatever is left now; the fields stand still; judged, nothing is kept", async () => {
    const before = driveForm(<CloseRestDialog {...shared} lines={lines} open />);
    before.change(ar.purchases.claims.qtyOf.replace("{item}", "سكر"), "2");
    act.send.mockRejectedValueOnce(new Error("Failed to fetch"));
    await before.submit();
    expect(tab.size).toBe(1);
    // a new page: 3 of the 5 are left, for the lost request had closed 2
    const f = driveForm(<CloseRestDialog {...shared} lines={[{ ...lines[0], open: 3 }]} open />);
    expect(f.value(ar.purchases.claims.qtyOf.replace("{item}", "سكر"))).toBe("2");
    expect(f.elements().filter((e) => "disabled" in e.props && "onChange" in e.props).every((e) => e.props.disabled === true)).toBe(true);
    expect(f.elements().some((e) => e.props.tone === "warning" && e.props.children === ar.purchases.claims.lost)).toBe(true);
    act.send.mockResolvedValueOnce(fail("NOT_AUTHENTICATED"));
    await f.submit();
    expect(tab.size).toBe(1); // the session is over: not judged
    act.send.mockResolvedValueOnce(ok({ id: "k", number: "CLM-1", status: "open", replayed: true }));
    await f.submit();
    for (const n of [1, 2]) expect(act.send.mock.calls[n][0]).toEqual(act.send.mock.calls[0][0]);
    expect(tab.size).toBe(0);
  });
  it("recorded and cancelled since: that is said, and not that it was recorded now", async () => {
    const f = driveForm(<CloseRestDialog {...shared} lines={lines} open />);
    act.send.mockRejectedValueOnce(new Error("x")).mockResolvedValueOnce(ok({ id: "k", number: "CLM-1", status: "cancelled", replayed: true }));
    await f.submit(); await f.submit();
    expect(act.success).not.toHaveBeenCalled();
    expect(act.warning.mock.calls[0][0]).toBe(ar.purchases.claims.cancelledSince.replace("{number}", "CLM-1"));
  });
  it("a refusal judges it: the fields are free again, and the next press sends what is typed then", async () => {
    const f = driveForm(<CloseRestDialog {...shared} lines={lines} open />);
    act.send.mockRejectedValueOnce(new Error("x")).mockResolvedValueOnce(vf({ field: "claim_date", code: "future" })).mockResolvedValueOnce(ok({ id: "k", number: "CLM-1" }));
    await f.submit(); await f.submit();
    expect(tab.size).toBe(0);
    f.change(ar.purchases.claims.notes, "صُحّح");
    await f.submit();
    expect(act.send.mock.calls[2][0]).toMatchObject({ notes: "صُحّح" });
  });
  it("a cancel goes again under its id", async () => {
    const f = driveForm(<UndoDialog companyId="c" claim={claim} what="claim" open onClose={() => {}} onDone={() => {}} />);
    const dialog = () => f.elements().find((e) => "onConfirm" in e.props)!.props as { onConfirm: () => void; reason: { onChange: (v: string) => void } };
    dialog().reason.onChange("خطأ");
    act.send.mockRejectedValueOnce(new Error("x")).mockResolvedValueOnce(ok({ replayed: true }));
    dialog().onConfirm(); await new Promise((r) => setTimeout(r));
    dialog().onConfirm(); await new Promise((r) => setTimeout(r));
    expect(act.send.mock.calls[1][0]).toEqual(act.send.mock.calls[0][0]);
    expect(act.success).toHaveBeenCalledTimes(1);
  });
});

describe("a claim on an import, with its freight", () => {
  beforeEach(() => { tab.clear(); page.known = {}; act.send.mockReset(); act.success.mockReset(); act.warning.mockReset(); (globalThis as { driven?: boolean }).driven = true; return () => { (globalThis as { driven?: boolean }).driven = false; }; });
  const c = ar.purchases.claims, box = c.withExpenses, qtyOf = c.qtyOf.replace("{item}", "سكر");
  const line = (expenseTransit: string, open = 5) => ({ lineId: "A", itemName: "سكر", unitId: "u", unitName: "كيلو", open, expenseTransit, factor: "1", baseOpen: String(open), ordered: "100", taken: "0", net: "1000.00" });
  const importOf = { rate: "2500", cif: true, credit: null, kept: false };
  const at = (over: object = {}) => ({ companyId: "c", invoice: { id: "inv", currency: "USD" as const, importOf: { ...importOf, ...over } }, onClose: () => {}, onDone: () => {} });
  const texts = (f: ReturnType<typeof driveForm>) => f.elements().map((e) => e.props.children).filter((x): x is string => typeof x === "string").map((x) => x.replace(/[\u2066-\u2069\u200e\u200f]/g, ""));
  const ticked = (f: ReturnType<typeof driveForm>) => f.elements().find((e) => e.props.label === box)?.props as { checked: boolean; disabled: boolean } | undefined;
  const tick = (f: ReturnType<typeof driveForm>, checked: boolean) => (f.elements().find((e) => e.props.label === box)!.props.onChange as (e: object) => void)({ target: { checked } });
  const says = (f: ReturnType<typeof driveForm>, amount: string, total: string) => expect(texts(f)).toContain(c.withOn.replace("{amount}", amount).replace("{total}", total));

  it("typed, closed, the expenses distributed, opened again: what was typed stays, and the freight is that of today", () => {
    const f = driveForm(<CloseRestDialog {...at()} lines={[line("0.00")]} open />);
    f.change(qtyOf, "2");
    expect(texts(f)).toContain(c.withNone);
    f.reprops({ open: false });
    f.reprops({ lines: [line("55600.00")] });
    f.reprops({ open: true });
    expect(f.value(qtyOf)).toBe("2");
    says(f, "8.90 $", "28.90 $");
    expect(texts(f)).not.toContain(c.withNone);
    f.change(qtyOf, "5"); // the whole rest: all of the line's figure
    says(f, "22.24 $", "72.24 $");
  });
  it("ticked at first when the terms are CIF, empty otherwise; not there on a purchase that is no import", async () => {
    const f = driveForm(<CloseRestDialog {...at()} lines={[line("55600.00")]} open />);
    expect(ticked(f)?.checked).toBe(true); expect(texts(f)).toContain(c.withCif);
    tick(f, false); expect(texts(f)).toContain(c.withOff);
    act.send.mockResolvedValueOnce(ok({ id: "k", number: "CLM-1", amount: 50, freight_amount: 0 }));
    await f.submit();
    expect("includesExpenses" in act.send.mock.calls[0][0]).toBe(false);
    expect(act.success.mock.calls[0][0]).toBe(c.posted.open.replace("{number}", "CLM-1"));
    const g = driveForm(<CloseRestDialog {...at({ cif: false })} lines={[line("55600.00")]} open />);
    expect(ticked(g)?.checked).toBe(false); expect(texts(g)).not.toContain(c.withCif);
    const h = driveForm(<CloseRestDialog {...at()} invoice={{ id: "inv", currency: "USD" }} lines={[line("55600.00")]} open />);
    expect(ticked(h)).toBeUndefined();
  });
  it("what is shown is what is sent; the note names what was recorded, not what the page reckoned", async () => {
    const f = driveForm(<CloseRestDialog {...at()} lines={[line("55600.00")]} open />);
    act.send.mockResolvedValueOnce(ok({ id: "k", number: "CLM-1", amount: 73, freight_amount: 23, includes_expenses: true }));
    await f.submit();
    expect(act.send.mock.calls[0][0]).toMatchObject({ includesExpenses: true });
    expect(String(act.success.mock.calls[0][0]).replace(/[\u2066-\u2069]/g, "")).toBe(c.postedWith.open.replace("{number}", "CLM-1").replace("{amount}", "73.00 $").replace("{freight}", "23.00 $"));
  });
  it("no answer: the box stands as it was sent, the amount is not said, and the same request goes again", async () => {
    const before = driveForm(<CloseRestDialog {...at()} lines={[line("55600.00")]} open />);
    act.send.mockRejectedValueOnce(new Error("Failed to fetch"));
    await before.submit();
    const f = driveForm(<CloseRestDialog {...at({ cif: false })} lines={[line("99999.00", 3)]} open />); // the page reloaded; the terms changed meanwhile
    expect(ticked(f)).toMatchObject({ checked: true, disabled: true });
    expect(texts(f).some((x) => x.includes("يُطلب منه فوق ثمن"))).toBe(false);
    act.send.mockResolvedValueOnce(ok({ id: "k", number: "CLM-1", replayed: true }));
    await f.submit();
    expect(act.send.mock.calls[1][0]).toEqual(act.send.mock.calls[0][0]);
  });
  it("a request kept by the app of before goes again without the key, and the box is empty, on a CIF invoice too", async () => {
    const body = { companyId: "c", requestId: U(7), invoiceId: "inv", outcome: "open", lines: [{ invoiceLineId: "A", unitId: "u", qty: "2", reason: "missing" }] };
    keepClaim(window.sessionStorage, place, { body, view: { rows: [{ ...line("0.00"), qty: "2", reason: "missing" }], outcome: "open", date: "", supplierRef: "", notes: "" } });
    const f = driveForm(<CloseRestDialog {...at()} lines={[line("55600.00")]} open />);
    expect(ticked(f)).toMatchObject({ checked: false, disabled: true });
    act.send.mockResolvedValueOnce(ok({ id: "k", number: "CLM-1", replayed: true }));
    await f.submit();
    expect(act.send.mock.calls[0][0]).toEqual(body);
  });
  it("with no goods left to spread it over, the freight is said to be a loss, the box empty or «رفض» chosen; with some left, spread; by the lines of today", () => {
    const whole = (ordered: string) => ({ ...line("50000.00", 10), ordered });
    const refuse = (g: ReturnType<typeof driveForm>) => (g.elements().find((e) => "legend" in e.props)!.props.onChange as (v: string) => void)("rejected");
    const says = (f: ReturnType<typeof driveForm>, ...keys: (keyof typeof c)[]) => expect((["withOff", "withOffLoss", "withRefused", "withRefusedLoss"] as const).filter((k) => texts(f).includes(c[k]))).toEqual(keys);
    const f = driveForm(<CloseRestDialog {...at({ cif: false })} lines={[whole("10")]} open />);
    says(f, "withOffLoss");
    f.change(qtyOf, "9"); says(f, "withOff"); // one is awaited still
    f.change(qtyOf, "10"); says(f, "withOffLoss");
    refuse(f); tick(f, true); says(f, "withRefusedLoss");
    f.reprops({ open: false }); f.reprops({ lines: [whole("12")] }); f.reprops({ open: true }); // two arrived meanwhile: what was typed stays, the sentence follows
    expect(f.value(qtyOf)).toBe("10"); says(f, "withRefused");
    tick(f, false); says(f, "withOff");
    const other = driveForm(<CloseRestDialog {...at({ cif: false, kept: true })} lines={[whole("10")]} open />); // another item of the invoice arrived whole: its line is not in the dialog
    says(other, "withOff"); refuse(other); tick(other, true); says(other, "withRefused");
  });
  it("«رفض» here: the freight is lost with it, and how to spread it instead; in the answer's dialog, what can still be done", () => {
    const f = driveForm(<CloseRestDialog {...at()} lines={[line("55600.00")]} open />);
    const refuse = (g: ReturnType<typeof driveForm>) => (g.elements().find((e) => "legend" in e.props)!.props.onChange as (v: string) => void)("rejected");
    refuse(f); expect(texts(f)).toContain(c.withRefused);
    tick(f, false); expect(texts(f)).not.toContain(c.withRefused);
    const settle = (over: Partial<ClaimRow>) => driveForm(<SettleDialog companyId="c" claim={{ ...claim, currency: "USD", amount: 109.89, open: 109.89, freight: 29.89, openFreight: 29.89, ...over }} open onClose={() => {}} onDone={() => {}} />);
    const g = settle({});
    expect(texts(g)).toContain(c.openFreight.replace("{freight}", "29.89 $")); expect(texts(g)).not.toContain(c.openFreightRefused);
    refuse(g); expect(texts(g)).toContain(c.openFreightRefused);
    const h = settle({ openFreight: 0 }); refuse(h);
    expect(texts(h).filter((x) => x === c.openFreightRefused || x.startsWith("منه شحن"))).toEqual([]);
  });
});

describe("what the cancel of an answer says", () => {
  it.each(langs)("the credit note's own total, with its tax; a loss without it (%s)", (l) => {
    const say = (last: ClaimRow["lastSettlement"]) => dialogs.undoWords(of(l, "purchases.claims") as never, last, "SDG");
    expect(say({ id: "s", outcome: "accepted", amount: 200, tax: 34 })).toMatch(/234.*34/);
    expect(say({ id: "s", outcome: "accepted", amount: 200, tax: 34 })).not.toMatch(/(?<!\d)200(?!\d)/);
    expect(say({ id: "s", outcome: "accepted", amount: 200, tax: 0 })).toMatch(/200/);
    expect(say({ id: "s", outcome: "rejected", amount: 200, tax: 34 })).toMatch(/200/);
  });
  it("more than is open of a claim with tax: the amount is said to be before it", () => {
    const say = (taxed: boolean) => claimErrorsOf(of("ar", "purchases.claims.errors"), of("ar", "purchases.errors"), of("ar", "errors"), vf({ field: "amount", code: "exceeds_open", open: 200 }), { currency: "SDG", taxed, shown: ["amount"], anyItem: "—" }).fields.amount;
    expect(say(true)).toContain("قبل الضريبة"); expect(say(false)).not.toContain("الضريبة");
  });
});

it("a kept request that cannot be read is removed, and nobody reads another's", () => {
  const store = window.sessionStorage;
  keepClaim(store, place, { body: { companyId: "c", requestId: U(1) }, view: {} });
  expect(readClaim(store, place)?.body.requestId).toBe(U(1));
  expect(readClaim(store, { ...place, userId: "other" })).toBeNull(); expect(readClaim(store, { ...place, claimId: "k" })).toBeNull();
  tab.set([...tab.keys()][0], "{"); expect(readClaim(store, place)).toBeNull(); expect(tab.size).toBe(0);
});

it("the age of a claim is in whole days", () => { expect([claimAge("2027-01-02", "2027-01-02"), claimAge("2026-12-30", "2027-01-02"), claimAge("2027-01-03", "2027-01-02")]).toEqual([0, 3, 0]); });

it("no page puts the claims off to a later update, and the word an older build may still be sent is kept", () => {
  for (const [, m] of langs) expect(m.purchases.errors.lines.stale_later_invoice).toBeTruthy();
  for (const [, m] of langs) expect(JSON.stringify(m.purchases).match(/التحديث القادم|with the next update/g)?.length).toBe(1);
});
