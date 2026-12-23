import { getTranslations } from "next-intl/server";
import type { ReactNode } from "react";
import { VoucherDocView, VoucherListView, VoucherNewView } from "@/features/inventory/components/stock/views-vouchers";
import type { VoucherTab } from "@/features/inventory/components/stock/views-vouchers";
import type { StockCtx } from "@/features/inventory/components/stock/views-common";
import { planMessages, voucherErrorPlan } from "@/features/inventory/components/stock/voucher-model";
import { toVoucherEditorLines } from "@/features/inventory/components/stock/voucher-lines";
import { isoToDisplay } from "@/lib/date/dates";
import type { ActionResult } from "@/lib/actions/result";
import type { VoucherDirection } from "@/types/voucher";
import { letterheadFrom } from "@/components/print-letterhead";
import { sampleCompany, sampleLogo } from "./print-sample";
import { I, BT, sampleFractions, sampleNames, sampleWarehouses, W } from "./stock-sample";
import { reasonsWithoutAccounts, sampleAverages, sampleReasons, sampleVoucher, sampleVoucherList } from "./voucher-sample";

type Sp = Record<string, string | string[] | undefined>;
const fail = (code: "VALIDATION_FAILED" | "INSUFFICIENT_STOCK" | "PERIOD_CLOSED" | "INSUFFICIENT_PERMISSION" | "EXPIRED_BATCH", detail: unknown): ActionResult<never> => ({ ok: false, code, detail });

/** The errors a preview shows, by name (?error=): what the server's refusals look like on the screen, in plain Arabic. */
function refusal(name: string, today: string): ActionResult<never> | undefined {
  switch (name) {
    case "line": return fail("VALIDATION_FAILED", { errors: [{ line: 1, field: "qty", code: "fraction_not_allowed" }, { line: 2, field: "batch_no", code: "BATCH_REQUIRED" }, { line: 2, field: "expiry_date", code: "required" }] });
    case "header": return fail("VALIDATION_FAILED", { errors: [{ field: "reason_id", code: "account_not_mapped" }, { field: "warehouse_id", code: "inactive" }] });
    case "stock": return fail("INSUFFICIENT_STOCK", { item_id: I.sugar, available: "5", requested: "12" });
    case "period": return fail("PERIOD_CLOSED", { date: "2026-11-26" });
    case "count": return fail("VALIDATION_FAILED", { errors: [COUNT_REFUSAL] });
    case "countToday": return fail("VALIDATION_FAILED", { errors: [{ ...COUNT_REFUSAL, count_date: today }] });
    case "opening": return fail("VALIDATION_FAILED", { errors: [{ line: 2, field: "doc_date", code: "before_opening", opening_date: "2026-01-01" }] });
    case "nofiscal": return fail("VALIDATION_FAILED", { errors: [{ field: "doc_date", code: "no_fiscal_period" }] });
    case "date": return fail("VALIDATION_FAILED", { errors: [{ field: "doc_date", code: "future" }] });
    case "nopost": return fail("INSUFFICIENT_PERMISSION", { permission: "inventory.voucher.post" });
    case "cost": return fail("VALIDATION_FAILED", { errors: [{ line: 1, field: "unit_cost", code: "cost_required", item_id: I.sugar }] });
    case "postreason": return fail("VALIDATION_FAILED", { errors: [{ field: "reason_id", code: "account_not_mapped" }] });
    case "postaccount": return fail("VALIDATION_FAILED", { errors: [{ field: "reason_id", code: "account_invalid" }] });
    case "postwarehouse": return fail("VALIDATION_FAILED", { errors: [{ field: "warehouse_id", code: "inactive", warehouse_id: W.main }] });
    case "expired": return fail("EXPIRED_BATCH", { batch_id: BT.milkA, expiry_date: "2026-10-01" });
    default: return undefined;
  }
}

/** What the database says when the date is on or before a posted count of the item (line 1) in the warehouse. */
export const COUNT_REFUSAL = { line: 1, field: "doc_date", code: "before_count", count_id: "00000000-0000-4000-8000-0000000000c1", count_number: "CNT-MAIN-000007", count_date: "2026-12-01" };

/** The past day the dated previews use (a voucher dated two days before its posting, as the first back-dated one). */
export const PAST_DAY = "2026-11-26";

/** Voucher previews (side task SV-b): ?as=store = no inventory.cost.view (no cost key anywhere), ?error=line|header|stock|period|nopost|cost|expired|date, ?dated=1 = a voucher with a past date (O32). */
export function voucherScreens(ctx: StockCtx, sp: Sp, direction: VoucherDirection, kind: "list" | "new" | "draft" | "posted"): () => Promise<ReactNode> {
  return async () => {
    const costVisible = ctx.can.costView;
    const te = await getTranslations("errors");
    const err = typeof sp.error === "string" ? refusal(sp.error, ctx.today) : undefined;
    const dated = sp.dated === "1";
    const doc = sampleVoucher(direction, kind === "posted" ? "posted" : "draft", costVisible, dated ? PAST_DAY : undefined);
    const reasons = ctx.can.costView ? sampleReasons : reasonsWithoutAccounts(sampleReasons);
    const mine = reasons.filter((r) => r.direction === direction);
    const itemNames = Object.fromEntries(doc.lines.map((l) => [l.itemId, l.itemNameAr]));
    const lines = doc.lines.map((l) => ({ itemId: l.itemId, batchId: l.batchId ?? "" }));
    const view = err ? planMessages(voucherErrorPlan(err, { costVisible, itemNames, lines, day: isoToDisplay, today: ctx.today }), (m) => te(m.key, m.values)) : undefined;
    const tab: VoucherTab = sp.tab === "drafts" || sp.tab === "posted" ? sp.tab : "all";
    if (kind === "list") return VoucherListView({ ctx, direction, list: sp.empty === "1" ? { rows: [], hasMore: false, costVisible } : sampleVoucherList(direction, costVisible), tab, warehouses: sampleWarehouses, warehouseId: typeof sp.warehouse === "string" ? sp.warehouse : "" });
    if (kind === "new") {
      const first = mine.find((r) => r.isActive && r.usable);
      return VoucherNewView({
        ctx, direction, warehouses: sampleWarehouses, reasons: mine, defaultWarehouseId: W.main,
        initial: sp.filled === "1" || dated || view ? { warehouseId: W.main, reasonId: sp.reason === "unmapped" ? mine.find((r) => !r.usable && r.isActive)?.id ?? "" : first?.id ?? "", note: "", docDate: dated ? PAST_DAY : ctx.today, lines: toVoucherEditorLines(doc, sampleNames, "ar", sampleFractions, costVisible ? sampleAverages : null).map((l) => ({ ...l, key: `n-${l.key}` })) } : undefined,
        preview: view ? { errors: view } : undefined,
      });
    }
    return VoucherDocView({
      letterhead: await letterheadFrom(sampleCompany, sampleLogo),
      ctx, doc, names: sampleNames, warehouses: sampleWarehouses, reasons: mine, averages: costVisible ? sampleAverages : null,
      preview: err && !["line", "header", "cost", "date", "nofiscal"].includes(String(sp.error)) ? { error: err, replayed: sp.replayed === "1" } : sp.replayed === "1" ? { replayed: true } : undefined,
      editorPreview: sp.saveOk === "1" ? { saveAs: doc.number } : view && ["line", "header", "cost", "date", "nofiscal"].includes(String(sp.error)) ? { errors: view } : undefined,
    });
  };
}
