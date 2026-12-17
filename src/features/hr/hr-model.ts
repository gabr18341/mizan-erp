// The HR screens' arithmetic and batch building (T005 Task 12), pure and browser-safe: BigInt cents, no decimal.js, no float. The server
// computes and stores every figure; these functions normalise what a person typed, PREVIEW what the server will compute (the advance
// schedule, the payslip breakdown) and turn the taps of «حضور اليوم» into the rows attendance_record takes.
import { parseUnits, unitsToFixed } from "@/lib/money/decimal-text";
import { parseAmountInput } from "@/lib/money/parse";

const ZERO = BigInt(0);
const ONE = BigInt(1);

// ------------------------------------------------------------------ numbers as typed

/**
 * A number as a person typed it, normalised once: Arabic-Indic and Persian digits, the Arabic separators and 3-digit grouping become ASCII
 * ("٢٬٥٠٠" -> "2500"). Empty stays "". Text that is not a number is returned trimmed, so every later check refuses it (never dropped).
 */
export function typed(text: string | null | undefined): string {
  const t = (text ?? "").trim();
  if (t === "") return "";
  return parseAmountInput(t) ?? t;
}

/** A typed field holding something that is not a number (empty is not bad: it is absent). */
export const badNumber = (text: string | null | undefined): boolean => (text ?? "").trim() !== "" && parseAmountInput((text ?? "").trim()) === null;

/** A non-negative amount with at most `scale` decimals, as typed (normalised); null when it is not one. */
export function amountText(text: string | null | undefined, scale = 2): string | null {
  const t = typed(text);
  if (!new RegExp(`^\\d+(\\.\\d{1,${scale}})?$`).test(t)) return null;
  return t;
}

/** A whole number 0..max as typed (Arabic digits accepted); null otherwise. */
export function wholeNumber(text: string | null | undefined, max: number): number | null {
  const t = typed(text);
  if (!/^\d{1,6}$/.test(t)) return null;
  const n = Number(t);
  return n <= max ? n : null;
}

const cents = (v: string | number) => parseUnits(String(v), 2) ?? ZERO;
const fixed2 = (u: bigint) => unitsToFixed(u, 2);

// ------------------------------------------------------------------ the advance schedule (advance_create, 20270120000007 H)

export type ScheduleInput = { amount: string; installments?: string; installmentAmount?: string; startMonth: string };
export type SchedulePreview = { ok: true; parts: { month: string; amount: string }[] } | { ok: false; field: "amount" | "installments" | "installment_amount" | "start_month"; code: string };

/** "YYYY-MM" plus n months. */
export function addMonths(month: string, n: number): string {
  const [y, m] = month.split("-").map(Number);
  const k = y * 12 + (m - 1) + n;
  return `${Math.floor(k / 12)}-${String((k % 12) + 1).padStart(2, "0")}`;
}

/**
 * The schedule the server will store: n installments => n equal parts to the cent, the remainder on the last; an installment amount k =>
 * ceil(amount / k) parts of k, the rest last (more than 60 = installment_amount/too_small). Months from start_month, one a month.
 */
export function installmentSchedule(i: ScheduleInput): SchedulePreview {
  const a = amountText(i.amount);
  if (a === null || cents(a) <= ZERO) return { ok: false, field: "amount", code: "invalid" };
  if (!/^\d{4}-(0[1-9]|1[0-2])$/.test(i.startMonth)) return { ok: false, field: "start_month", code: "invalid" };
  const total = cents(a);
  let amounts: bigint[] = [];
  if ((i.installmentAmount ?? "").trim() !== "") {
    const k = amountText(i.installmentAmount);
    if (k === null || cents(k) <= ZERO) return { ok: false, field: "installment_amount", code: "invalid" };
    const each = cents(k);
    const n = (total + each - ONE) / each;
    if (n > BigInt(60)) return { ok: false, field: "installment_amount", code: "too_small" };
    for (let x = BigInt(1); x < n; x++) amounts.push(each);
    amounts.push(total - each * (n - ONE));
  } else {
    const n = wholeNumber(i.installments, 60);
    if (n === null || n < 1) return { ok: false, field: "installments", code: "invalid" };
    const each = total / BigInt(n);
    if (each <= ZERO) return { ok: false, field: "installments", code: "invalid" };
    amounts = Array.from({ length: n }, () => each);
    amounts[n - 1] = total - each * BigInt(n - 1);
  }
  return { ok: true, parts: amounts.map((u, k) => ({ month: addMonths(i.startMonth, k), amount: fixed2(u) })) };
}

// ------------------------------------------------------------------ «حضور اليوم»: taps -> attendance_record rows

/** What the manager set for one employee today. A row not in the map is present (q6). */
export type Mark = { status: "present" | "absent" | "leave"; leaveTypeId?: string; lateMinutes?: string; overtimeHours?: string; note?: string };
export type AttendanceRowIn = { employee_id: string; day: string; status: "present" | "absent" | "leave"; leave_type_id?: string; late_minutes?: number; overtime_hours?: number; note?: string };
export type StoredDay = { status: "present" | "absent" | "leave"; leaveTypeId: string | null; lateMinutes: number; overtimeHours: number; note?: string | null };
export type BatchProblem = { employeeId: string; field: "late_minutes" | "overtime_hours" | "leave_type_id"; code: "invalid" | "required" };

/** A mark as the server would store it, or null for a plain present day (nothing stored). Problems are returned apart. */
function normalise(employeeId: string, m: Mark, problems: BatchProblem[]): StoredDay | null {
  if (m.status === "absent") return { status: "absent", leaveTypeId: null, lateMinutes: 0, overtimeHours: 0 };
  if (m.status === "leave") {
    if (!m.leaveTypeId) problems.push({ employeeId, field: "leave_type_id", code: "required" });
    return { status: "leave", leaveTypeId: m.leaveTypeId ?? null, lateMinutes: 0, overtimeHours: 0 };
  }
  const late = (m.lateMinutes ?? "").trim() === "" ? 0 : wholeNumber(m.lateMinutes, 1440);
  const ot = (m.overtimeHours ?? "").trim() === "" ? "0" : amountText(m.overtimeHours, 2);
  if (late === null) problems.push({ employeeId, field: "late_minutes", code: "invalid" });
  if (ot === null || Number(ot) > 24) problems.push({ employeeId, field: "overtime_hours", code: "invalid" });
  const lateMinutes = late ?? 0;
  const overtimeHours = ot === null ? 0 : Number(ot);
  if (lateMinutes === 0 && overtimeHours === 0) return null;
  return { status: "present", leaveTypeId: null, lateMinutes, overtimeHours };
}

const same = (a: StoredDay | null, b: StoredDay | null) =>
  a === null || b === null ? a === b
    : a.status === b.status && (a.leaveTypeId ?? null) === (b.leaveTypeId ?? null) && a.lateMinutes === b.lateMinutes && a.overtimeHours === b.overtimeHours;

/**
 * The rows to send for a day: only what CHANGED against what is stored (a tap back to «حاضر» on a stored exception sends {status:'present'},
 * which clears the day). Nothing changed = no rows. Problems (a lateness that is not a number, a leave without its type) stop the batch:
 * the screen marks the row and sends nothing (the server would refuse the whole batch anyway).
 */
export function attendanceBatch(day: string, marks: Record<string, Mark>, stored: Record<string, StoredDay>): { rows: AttendanceRowIn[]; problems: BatchProblem[] } {
  const problems: BatchProblem[] = [];
  const rows: AttendanceRowIn[] = [];
  const ids = [...new Set([...Object.keys(marks), ...Object.keys(stored)])].sort();
  for (const id of ids) {
    const want = id in marks ? normalise(id, marks[id], problems) : stored[id] ?? null;
    const have = stored[id] ?? null;
    if (same(want, have)) continue;
    const note = marks[id]?.note?.trim();
    if (want === null) { rows.push({ employee_id: id, day, status: "present" }); continue; }
    rows.push({
      employee_id: id, day, status: want.status,
      ...(want.status === "leave" && want.leaveTypeId ? { leave_type_id: want.leaveTypeId } : {}),
      ...(want.lateMinutes > 0 ? { late_minutes: want.lateMinutes } : {}),
      ...(want.overtimeHours > 0 ? { overtime_hours: want.overtimeHours } : {}),
      ...(note ? { note } : {}),
    });
  }
  return { rows, problems };
}

/** How many employees are away from «حاضر» on the screen (the save bar's count). */
export function exceptionCount(marks: Record<string, Mark>, stored: Record<string, StoredDay>): number {
  const ids = new Set([...Object.keys(marks), ...Object.keys(stored)]);
  // a typed "0", "٠" or "0.0" is no exception (fix round 1): the value is read as a number, whatever its digits
  const some = (v: string | undefined) => { const x = typed(v); return x !== "" && !(/^\d+(\.\d+)?$/.test(x) && Number(x) === 0); };
  let n = 0;
  for (const id of ids) {
    const m = marks[id];
    if (m ? m.status !== "present" || some(m.lateMinutes) || some(m.overtimeHours) : stored[id]) n++;
  }
  return n;
}

// ------------------------------------------------------------------ the payslip / payroll line, as displayed

export type LineFigures = {
  basic: number; absence: number; late: number; overtime: number; allowances: number; deductions: number; adjustments: number; advances: number;
  net: number; paid_amount?: number; paidAmount?: number;
};
export type SlipRow = { key: "basic" | "absence" | "late" | "overtime" | "allowances" | "deductions" | "adjustments" | "advances"; amount: string; sign: 1 | -1 };

/**
 * The lines of a payslip in the order a person reads them: what he earned, then what came off. Zero lines are left out (the basic always
 * stays). Each amount is shown positive with its sign apart; adjustments keep their own sign (a penalty or a correction may be negative).
 * `check` is the net recomputed from the rows: it must equal the stored net (the slip adds up).
 */
export function slipRows(l: LineFigures): { rows: SlipRow[]; net: string; owed: string; check: string } {
  const plus: [SlipRow["key"], number][] = [["basic", l.basic], ["overtime", l.overtime], ["allowances", l.allowances]];
  const minus: [SlipRow["key"], number][] = [["absence", l.absence], ["late", l.late], ["deductions", l.deductions], ["advances", l.advances]];
  const rows: SlipRow[] = [];
  let sum = ZERO;
  for (const [key, v] of plus) {
    const c = cents(v);
    sum += c;
    if (c !== ZERO || key === "basic") rows.push({ key, amount: fixed2(c), sign: 1 });
  }
  const adj = cents(l.adjustments);
  sum += adj;
  if (adj !== ZERO) rows.push({ key: "adjustments", amount: fixed2(adj < ZERO ? -adj : adj), sign: adj < ZERO ? -1 : 1 });
  for (const [key, v] of minus) {
    const c = cents(v);
    sum -= c;
    if (c !== ZERO) rows.push({ key, amount: fixed2(c), sign: -1 });
  }
  const paid = cents(l.paid_amount ?? l.paidAmount ?? 0);
  const net = cents(l.net);
  return { rows, net: fixed2(net), owed: fixed2(net - paid > ZERO ? net - paid : ZERO), check: fixed2(sum) };
}

/** Sum of the owed amounts (net - paid, never below 0) of the lines picked for a payment. */
export function owedTotal(lines: { net: number; paidAmount: number }[]): string {
  let s = ZERO;
  for (const l of lines) {
    const d = cents(l.net) - cents(l.paidAmount);
    if (d > ZERO) s += d;
  }
  return fixed2(s);
}

// ------------------------------------------------------------------ refusals of the payroll flow (20270120000008 F, G)

/** run_id/changed of payroll_run_approve: who was added or removed and how many adjustments would drop; null for any other refusal. */
export function approveChanged(result: { ok: boolean; code?: string; detail?: unknown } | null | undefined): { added: number; removed: number; adjustmentsDropped: number } | null {
  if (!result || result.ok || result.code !== "VALIDATION_FAILED") return null;
  const errs = (result.detail as { errors?: Record<string, unknown>[] } | undefined)?.errors ?? [];
  const e = errs.find((x) => x.field === "run_id" && x.code === "changed");
  if (!e) return null;
  const count = (v: unknown) => (Array.isArray(v) ? v.length : typeof v === "number" ? v : 0);
  return { added: count(e.added), removed: count(e.removed), adjustmentsDropped: count(e.adjustments_dropped) };
}

/** "YYYY-MM" of a date or month text. */
export const monthOf = (d: string) => d.slice(0, 7);

/** The WhatsApp message of a payslip link (the name, the month, the link; no amount in the message itself). */
export function payslipMessage(template: (v: Record<string, string>) => string, name: string, month: string, link: string): string {
  return template({ name, month, link });
}

/** The exact sum of money amounts (JSON numbers of numeric columns), as a 2-decimal text: never a float sum. */
export function sumMoney(values: (number | string)[]): string {
  let s = ZERO;
  for (const v of values) s += cents(v);
  return fixed2(s);
}
