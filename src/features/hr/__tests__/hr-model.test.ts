import { describe, expect, it } from "vitest";
import {
  addMonths, amountText, approveChanged, attendanceBatch, badNumber, exceptionCount, installmentSchedule, owedTotal, slipRows, typed, wholeNumber,
} from "../hr-model";

describe("number normalisation", () => {
  it("turns Arabic digits and separators into ASCII once", () => {
    expect(typed("٢٬٥٠٠")).toBe("2500");
    expect(typed(" ۱۲۰٫۵ ")).toBe("120.5");
    expect(typed("1,500,000")).toBe("1500000");
    expect(typed("")).toBe("");
  });
  it("keeps what is not a number as typed so it is refused, never dropped", () => {
    expect(typed("abc")).toBe("abc");
    expect(badNumber("abc")).toBe(true);
    expect(badNumber("")).toBe(false);
    expect(badNumber("٣٠")).toBe(false);
  });
  it("reads amounts and whole numbers with their limits", () => {
    expect(amountText("١٠٠٫٢٥")).toBe("100.25");
    expect(amountText("10.255")).toBeNull();
    expect(amountText("-5")).toBeNull();
    expect(wholeNumber("٤٥", 1440)).toBe(45);
    expect(wholeNumber("1441", 1440)).toBeNull();
    expect(wholeNumber("1.5", 60)).toBeNull();
  });
});

describe("installment schedule (advance_create H)", () => {
  it("300,000 in 3 = 3 x 100,000 from the start month", () => {
    const s = installmentSchedule({ amount: "300000", installments: "3", startMonth: "2026-11" });
    expect(s).toEqual({ ok: true, parts: [{ month: "2026-11", amount: "100000.00" }, { month: "2026-12", amount: "100000.00" }, { month: "2027-01", amount: "100000.00" }] });
  });
  it("puts the remainder to the cent on the last installment", () => {
    const s = installmentSchedule({ amount: "100", installments: "3", startMonth: "2027-01" });
    expect(s.ok && s.parts.map((p) => p.amount)).toEqual(["33.33", "33.33", "33.34"]);
  });
  it("an installment amount k gives ceil(amount / k) parts of k, the rest last", () => {
    const s = installmentSchedule({ amount: "250000", installmentAmount: "١٠٠٬٠٠٠", startMonth: "2027-02" });
    expect(s.ok && s.parts.map((p) => `${p.month}=${p.amount}`)).toEqual(["2027-02=100000.00", "2027-03=100000.00", "2027-04=50000.00"]);
  });
  it("refuses more than 60 installments and bad input with the server's field", () => {
    expect(installmentSchedule({ amount: "1000", installmentAmount: "10", startMonth: "2027-01" })).toEqual({ ok: false, field: "installment_amount", code: "too_small" });
    expect(installmentSchedule({ amount: "1000", installments: "61", startMonth: "2027-01" })).toMatchObject({ ok: false, field: "installments" });
    expect(installmentSchedule({ amount: "x", installments: "2", startMonth: "2027-01" })).toMatchObject({ ok: false, field: "amount" });
    expect(installmentSchedule({ amount: "10", installments: "2", startMonth: "2027-13" })).toMatchObject({ ok: false, field: "start_month" });
  });
  it("adds months across the year", () => {
    expect(addMonths("2026-12", 1)).toBe("2027-01");
    expect(addMonths("2026-01", 25)).toBe("2028-02");
  });
});

describe("attendance batch («حضور اليوم»)", () => {
  const day = "2027-01-10";
  it("everyone present by default: nothing to send", () => {
    expect(attendanceBatch(day, {}, {})).toEqual({ rows: [], problems: [] });
    expect(attendanceBatch(day, { a: { status: "present" } }, {})).toEqual({ rows: [], problems: [] });
  });
  it("one tap per exception becomes one row", () => {
    const b = attendanceBatch(day, { a: { status: "absent" }, b: { status: "leave", leaveTypeId: "L" }, c: { status: "present", lateMinutes: "٢٠" }, d: { status: "present", overtimeHours: "1.5" } }, {});
    expect(b.problems).toEqual([]);
    expect(b.rows).toEqual([
      { employee_id: "a", day, status: "absent" },
      { employee_id: "b", day, status: "leave", leave_type_id: "L" },
      { employee_id: "c", day, status: "present", late_minutes: 20 },
      { employee_id: "d", day, status: "present", overtime_hours: 1.5 },
    ]);
  });
  it("sends only what changed against what is stored; back to present clears the stored day", () => {
    const stored = { a: { status: "absent" as const, leaveTypeId: null, lateMinutes: 0, overtimeHours: 0 }, b: { status: "absent" as const, leaveTypeId: null, lateMinutes: 0, overtimeHours: 0 } };
    const b = attendanceBatch(day, { a: { status: "absent" }, b: { status: "present" } }, stored);
    expect(b.rows).toEqual([{ employee_id: "b", day, status: "present" }]);
  });
  it("a stored exception the screen did not touch is not sent again", () => {
    const stored = { a: { status: "present" as const, leaveTypeId: null, lateMinutes: 15, overtimeHours: 0 } };
    expect(attendanceBatch(day, {}, stored).rows).toEqual([]);
  });
  it("problems stop the batch: a leave without its type, a lateness that is not a number", () => {
    const b = attendanceBatch(day, { a: { status: "leave" }, c: { status: "present", lateMinutes: "abc" }, d: { status: "present", overtimeHours: "30" } }, {});
    expect(b.problems).toEqual([
      { employeeId: "a", field: "leave_type_id", code: "required" },
      { employeeId: "c", field: "late_minutes", code: "invalid" },
      { employeeId: "d", field: "overtime_hours", code: "invalid" },
    ]);
  });
  it("counts the exceptions on screen", () => {
    expect(exceptionCount({ a: { status: "absent" }, b: { status: "present" }, c: { status: "present", lateMinutes: "5" } }, {})).toBe(2);
    expect(exceptionCount({ b: { status: "present" } }, { b: { status: "absent", leaveTypeId: null, lateMinutes: 0, overtimeHours: 0 } })).toBe(0);
    expect(exceptionCount({}, { b: { status: "absent", leaveTypeId: null, lateMinutes: 0, overtimeHours: 0 } })).toBe(1);
    // fix round 1: a zero typed in Arabic or with decimals is no exception
    expect(exceptionCount({ a: { status: "present", lateMinutes: "٠" }, b: { status: "present", overtimeHours: "0.0" }, c: { status: "present", lateMinutes: "٥" } }, {})).toBe(1);
  });
});

describe("payroll display (payslip)", () => {
  const line = { basic: 240000, absence: 24000, late: 1000, overtime: 3000, allowances: 10000, deductions: 5000, adjustments: 5000, advances: 20000, net: 208000, paidAmount: 100000 };
  it("earnings first, then what came off; the rows add up to the stored net", () => {
    const s = slipRows(line);
    expect(s.rows.map((r) => `${r.sign > 0 ? "+" : "-"}${r.key}=${r.amount}`)).toEqual([
      "+basic=240000.00", "+overtime=3000.00", "+allowances=10000.00", "+adjustments=5000.00", "-absence=24000.00", "-late=1000.00", "-deductions=5000.00", "-advances=20000.00",
    ]);
    expect(s.check).toBe(s.net);
    expect(s.owed).toBe("108000.00");
  });
  it("leaves zero lines out (the basic stays) and keeps a negative adjustment's sign", () => {
    const s = slipRows({ basic: 0, absence: 0, late: 0, overtime: 0, allowances: 0, deductions: 0, adjustments: -1500, advances: 0, net: -1500, paid_amount: 0 });
    expect(s.rows).toEqual([{ key: "basic", amount: "0.00", sign: 1 }, { key: "adjustments", amount: "1500.00", sign: -1 }]);
    expect(s.check).toBe("-1500.00");
    expect(s.owed).toBe("0.00");
  });
  it("sums what is still owed of the picked lines", () => {
    expect(owedTotal([{ net: 1000, paidAmount: 400 }, { net: 500, paidAmount: 500 }, { net: -200, paidAmount: 0 }])).toBe("600.00");
  });
  it("reads the approve refusal run_id/changed", () => {
    expect(approveChanged({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "run_id", code: "changed", added: ["x"], removed: [], adjustments_dropped: 2 }] } }))
      .toEqual({ added: 1, removed: 0, adjustmentsDropped: 2 });
    expect(approveChanged({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "net", code: "negative" }] } })).toBeNull();
    expect(approveChanged({ ok: true })).toBeNull();
  });
});
