// «ورديات نقطة البيع» (nav round N4 item 8, N4b): the shapes of the shifts list and of the Z / X report (report_shift_z,
// 20270112000007), and the pure pieces the pages and their tests share. No cost here: the report carries none.

/** how many shifts the list reads (the newest first) */
export const SHIFT_LIST_CAP = 200;

export type ShiftRow = {
  id: string; branchId: string; terminalId: string; terminal: string | null; cashierMemberId: string; status: "open" | "closed";
  openedAt: string; closedAt: string | null; closedByMemberId: string | null; countedCash: string | null; expectedCash: string | null;
  lateCash: string;
};

export type ShiftZ = {
  shiftId: string; branchId: string; terminalId: string; cashierMemberId: string; cashierName: string | null; status: "open" | "closed";
  openedAt: string; closedAt: string | null; invoices: number; total: string; byMethod: { method: string; currency: string; amount: string }[];
  usdReceived: string; opening: string; cashIn: string; cashOut: string; refundCash: string; expectedCash: string; countedCash: string | null;
  difference: string | null; lateCash: string; netDifference: string | null;
};

const str = (v: unknown): string => (v === null || v === undefined ? "0" : String(v));
const strOrNull = (v: unknown): string | null => (v === null || v === undefined ? null : String(v));

/** report_shift_z's answer as the page reads it (numbers as decimal strings). */
export function zOf(raw: Record<string, unknown>): ShiftZ {
  const by = Array.isArray(raw.by_method) ? raw.by_method : [];
  return {
    shiftId: String(raw.shift_id), branchId: String(raw.branch_id), terminalId: String(raw.terminal_id), cashierMemberId: String(raw.cashier_member_id),
    cashierName: typeof raw.cashier_name === "string" ? raw.cashier_name : null, status: raw.status === "open" ? "open" : "closed",
    openedAt: String(raw.opened_at), closedAt: strOrNull(raw.closed_at), invoices: Number(raw.invoices ?? 0), total: str(raw.total),
    byMethod: by.filter((b): b is Record<string, unknown> => !!b && typeof b === "object")
      .map((b) => ({ method: String(b.method), currency: String(b.currency), amount: str(b.amount) })),
    usdReceived: str(raw.usd_received), opening: str(raw.opening), cashIn: str(raw.cash_in), cashOut: str(raw.cash_out),
    refundCash: str(raw.refund_cash), expectedCash: str(raw.expected_cash), countedCash: strOrNull(raw.counted_cash),
    difference: strOrNull(raw.difference), lateCash: str(raw.late_cash), netDifference: strOrNull(raw.net_difference),
  };
}

/** over / short of a closed shift (counted − expected); null while it is open */
export function overShort(r: Pick<ShiftRow, "countedCash" | "expectedCash">): string | null {
  if (r.countedCash === null || r.expectedCash === null) return null;
  return (Math.round((Number(r.countedCash) - Number(r.expectedCash)) * 100) / 100).toFixed(2);
}

/** The tone of a difference: short = bad, over = warn, none = good. */
export const diffTone = (d: string | null): "good" | "bad" | "warn" | undefined =>
  d === null ? undefined : Number(d) < 0 ? "bad" : Number(d) > 0 ? "warn" : "good";

/**
 * The message key (posShifts.close.errors.<key>) of a failed online close (pos_shift_close, latest 20270113000012): only the shift's cashier
 * or a holder of pos.sync.resolve at its branch closes it (CASHIER_NOT_UPLOADER {field:'shift_id'}, mapped by the repository to
 * INSUFFICIENT_PERMISSION {reason:'cashier_not_uploader'}); a closed shift is shift_id/not_open; the count is an amount.
 */
export function closeErrorKey(r: { code: string; detail?: unknown }): string {
  const d = (r.detail ?? {}) as { reason?: unknown; field?: unknown; code?: unknown; errors?: { field?: unknown; code?: unknown }[] };
  if (r.code === "INSUFFICIENT_PERMISSION" && d.reason === "cashier_not_uploader") return "notCashier";
  if (r.code === "INSUFFICIENT_PERMISSION" || r.code === "BRANCH_OUT_OF_SCOPE") return "noPermission";
  const errs = Array.isArray(d.errors) ? d.errors : [d];
  if (r.code === "VALIDATION_FAILED") {
    if (errs.some((e) => e.field === "shift_id" && e.code === "not_open")) return "notOpen";
    if (errs.some((e) => e.field === "counted_cash" || e.field === "countedCash")) return "counted";
  }
  if (r.code === "NOT_FOUND") return "notFound";
  if (r.code === "PERIOD_CLOSED") return "periodClosed";
  if (r.code === "SUBSCRIPTION_READ_ONLY") return "readOnly";
  return "other";
}
