import { describe, expect, it } from "vitest";
import { zA4Html } from "@/pos/print/z";
import { closeErrorKey, diffTone, withServerFigures, zOf } from "../model";

describe("POS shifts (nav N4b item 8)", () => {
  it("reads report_shift_z with refund_cash, late_cash and the net difference", () => {
    const z = zOf({
      shift_id: "s", branch_id: "b", terminal_id: "t", cashier_member_id: "m", cashier_name: null, status: "closed", opened_at: "2026-12-06T08:00:00Z",
      closed_at: "2026-12-06T16:00:00Z", invoices: 3, total: 15000, by_method: [{ method: "cash", currency: "SDG", amount: 15000 }], usd_received: 0,
      opening: 1000, cash_in: 0, cash_out: 200, refund_cash: 500, expected_cash: 15300, counted_cash: 15250, difference: -50, late_cash: 100, net_difference: -150,
    });
    expect(z).toMatchObject({ status: "closed", invoices: 3, refundCash: "500", lateCash: "100", difference: "-50", netDifference: "-150", countedCash: "15250" });
    expect(z.byMethod).toEqual([{ method: "cash", currency: "SDG", amount: "15000" }]);
    // an open shift (X report): nothing counted yet
    expect(zOf({ status: "open", counted_cash: null, difference: null, net_difference: null, late_cash: 0 })).toMatchObject({ status: "open", countedCash: null, difference: null });
  });

  it("round 1, I5: the list's over / short is the server's net figure (late cash counted), never recomputed; open shifts have none", async () => {
    const row = (id: string, status: "open" | "closed") => ({ id, branchId: "b", terminalId: "t", terminal: null, cashierMemberId: "m", status, openedAt: "x", closedAt: null, closedByMemberId: null });
    const z = async (id: string) => (id === "gone" ? { ok: false as const, code: "NOT_FOUND" }
      : { ok: true as const, data: { status: "closed", difference: 5000, late_cash: 5000, net_difference: 0 } });
    const out = await withServerFigures([row("s1", "closed"), row("s2", "open"), row("gone", "closed")], z);
    expect(out.map((r) => [r.id, r.netDifference, r.lateCash])).toEqual([["s1", "0", "5000"], ["s2", null, "0"], ["gone", null, "0"]]);
    // round 2: a failed read is marked (the list says so with a retry), an open shift is not; a thrown call counts as failed
    expect(out.map((r) => !!r.figuresFailed)).toEqual([false, false, true]);
    const thrown = await withServerFigures([row("s9", "closed")], async () => { throw new Error("timeout"); });
    expect(thrown[0]).toMatchObject({ netDifference: null, figuresFailed: true });
    expect([diffTone("-1"), diffTone("1"), diffTone("0.00"), diffTone(null)]).toEqual(["bad", "warn", "good", undefined]);
  });

  it("maps every refusal of the online close to a sentence (O41: only the cashier or a supervisor)", () => {
    expect(closeErrorKey({ code: "INSUFFICIENT_PERMISSION", detail: { reason: "cashier_not_uploader" } })).toBe("notCashier");
    expect(closeErrorKey({ code: "INSUFFICIENT_PERMISSION" })).toBe("noPermission");
    expect(closeErrorKey({ code: "VALIDATION_FAILED", detail: { errors: [{ field: "shift_id", code: "not_open" }] } })).toBe("notOpen");
    expect(closeErrorKey({ code: "VALIDATION_FAILED", detail: { errors: [{ field: "counted_cash", code: "invalid" }] } })).toBe("counted");
    expect(closeErrorKey({ code: "PERIOD_CLOSED" })).toBe("periodClosed");
    expect(closeErrorKey({ code: "NOT_FOUND" })).toBe("notFound");
    expect(closeErrorKey({ code: "UNKNOWN" })).toBe("other");
  });

  it("the A4 report escapes every text and sets the page", () => {
    const html = zA4Html("تقرير <Z>", "جهاز & كاشير", [{ term: "<b>", value: "1,000.00" }], "ar");
    expect(html).toContain("size: A4");
    expect(html).toContain("تقرير &lt;Z&gt;");
    expect(html).toContain("جهاز &amp; كاشير");
    expect(html).not.toContain("<b>");
    expect(html).toContain('dir="rtl"');
  });
});
