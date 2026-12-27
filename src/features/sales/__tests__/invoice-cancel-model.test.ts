import { createTranslator } from "next-intl";
import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { fail } from "@/lib/actions/result";
import type { ActionErrorCode } from "@/lib/actions/result";
import type { InvoiceDetail } from "@/types/sales";
import { blockMessage, cancelBlock, cancelErrors } from "../components/invoice-cancel-model";

const tr = (messages: typeof ar, locale: string) => [createTranslator({ locale, messages, namespace: "sales.invoice.cancel" }), createTranslator({ locale, messages, namespace: "errors" })] as unknown as [ErrorsTranslator, ErrorsTranslator];
const [t, te] = tr(ar, "ar");
const S = ar.sales.invoice.cancel;
type Known = Pick<InvoiceDetail, "deliveryMode" | "allocated" | "total" | "lines">;
const inv = (over: Partial<Known> = {}): Known => ({ deliveryMode: "immediate", allocated: "0", total: "100.00", lines: [], ...over });
const later = (...lines: [string, string, string][]) => inv({ deliveryMode: "later", lines: lines.map(([delivered, cancelled, remaining]) => ({ delivery: { delivered, cancelled, remaining } })) as unknown as Known["lines"] });

describe("what the page knows before the person writes a reason", () => {
  it.each([
    ["nothing", inv(), "0", null],
    ["collections he may not read are no reason", inv({ allocated: null }), "0", null],
    ["nothing delivered yet", later(["0", "0", "5"]), "0", null],
    ["a delivery reversed", later(["0", "0", "5"], ["0", "0", "2"]), "0", null],
    ["a part returned", inv(), "40", "returned"],
    ["all of it returned", inv(), "100.0000", "returnedAll"],
    ["the rest cancelled in part, some still waits", later(["2", "1", "2"]), "40", "returnedLater"],
    ["the rest cancelled, the delivered part stands", later(["2", "3", "0"]), "60", "returned"],
    ["collected after the sale", inv({ allocated: "10" }), "0", "settled"],
    ["delivered in part", later(["0", "0", "3"], ["2", "0", "0"]), "0", "delivered"],
    ["a return is told before a receipt, as the server does", inv({ allocated: "10" }), "40", "returned"],
    ["a receipt before a delivery", { ...later(["2", "0", "0"]), allocated: "10" }, "0", "settled"],
  ] as const)("%s", (_, i, returned, block) => expect(cancelBlock(i as Known, returned)).toBe(block));

  it("who cancels a receipt is said only to who cannot", () => {
    expect(blockMessage(t, "settled", true)).toBe("حُصّل من هذه الفاتورة بعد البيع. ألغِ سند القبض أولاً من «السندات»، ثم ألغِ الفاتورة.");
    expect(blockMessage(t, "settled", false)).toBe("حُصّل من هذه الفاتورة بعد البيع. ألغِ سند القبض أولاً من «السندات»، ثم ألغِ الفاتورة. يلغيه المالك أو المحاسب.");
  });
});

describe("the server's refusals", () => {
  const line = (field: string, code: string) => fail("VALIDATION_FAILED", { errors: [{ field, code, line: 2 }] });
  const below = fail("VALIDATION_FAILED", { errors: [{ field: "cash_account_id", code: "balance_negative", cash_account_id: "b", name: "الخزينة" }] });
  it.each([
    ["a till's sale", fail("IN_USE", { reason: "pos_sale" }), S.refused.till],
    ["a return made meanwhile", fail("IN_USE", { reason: "has_returns" }), S.block.returned],
    ["a receipt posted meanwhile", fail("IN_USE", { reason: "has_settlements" }), `${S.block.settled} ${S.block.settledBy}`],
    ["a delivery made meanwhile", fail("IN_USE", { reason: "has_deliveries" }), S.block.delivered],
    ["today's period closed", fail("PERIOD_CLOSED", { date: "2026-12-27" }), "الفترة المحاسبية لتاريخ 27/12/2026 مقفلة — يعيد المالك فتحها"],
    ["no period for today", line("date", "no_fiscal_period"), S.refused.date.no_fiscal_period],
    ["the warehouse stopped", line("warehouse_id", "inactive"), S.refused.warehouse_id.inactive],
    ["the branch stopped", line("branch_id", "inactive"), S.refused.branch_id.inactive],
    ["an account stopped", line("account_id", "inactive"), S.refused.account_id.inactive],
    ["«ارجع» at the balance", below, S.refused.balance],
    ["his right taken away", fail("INSUFFICIENT_PERMISSION"), ar.errors.INSUFFICIENT_PERMISSION],
    ["anything else is never «check the marked fields»", line("lines", "too_many_lines"), ar.errors.UNKNOWN],
  ] as const)("%s", (_, res, form) => expect(cancelErrors(t, te, res, inv(), false)).toEqual({ form }));

  it("a return made meanwhile, with goods that still wait for delivery", () => {
    expect(cancelErrors(t, te, fail("IN_USE", { reason: "has_returns" }), later(["0", "0", "5"]), true).form).toBe(S.block.returnedLater);
  });
  it("the reason is said at its field", () => expect(cancelErrors(t, te, fail("VALIDATION_FAILED", { errors: [{ field: "reason", code: "invalid" }] }), inv(), true)).toEqual({ reason: S.refused.reason }));
  it("in English too", () => {
    const [e, ee] = tr(en as unknown as typeof ar, "en");
    const codes: [ActionErrorCode, object][] = [["IN_USE", { reason: "pos_sale" }], ["IN_USE", { reason: "has_settlements" }], ["PERIOD_CLOSED", { date: "2026-12-27" }]];
    for (const [code, d] of codes) expect(cancelErrors(e, ee, fail(code, d), inv(), false).form).toMatch(/^[A-Z][^؀-ۿ]+$/);
  });
  it("the two buttons never read alike (defect 25)", () => expect([S.button, S.back]).toEqual(["ألغِ الفاتورة", "تراجع"]));
});
