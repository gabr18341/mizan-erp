// The HR screens' reads (T005 Task 12). Amounts are numeric columns read as JSON numbers and formatted through their string form.
// Pay (salary, components, payroll lines) is read with hr.payroll.view only (q9): RLS returns no row of it to anyone else.

export type EmployeeStatus = "active" | "ended";
export type PayMethod = "cash" | "bank";

export type EmployeeRow = {
  id: string; code: string; fullName: string; phone: string | null; branchId: string; departmentId: string | null; jobTitle: string | null;
  memberId: string | null; payMethod: PayMethod; hiredOn: string; endedOn: string | null; status: EmployeeStatus; notes: string | null;
  /** shown only to hr.employees.manage (carry 3); the column itself is readable by any hr right (server-side privacy is a follow-up) */
  bankAccount: string | null;
};

/** An employee's contact data (T009): its own table, read with hr.view, hr.employees.manage or hr.payroll.view at his branch (RLS), never by a branch manager. */
export type EmployeeContact = {
  email: string | null; address: string | null; emergencyName: string | null; emergencyRelation: string | null; emergencyPhone: string | null;
};
export const NO_CONTACT: EmployeeContact = { email: null, address: null, emergencyName: null, emergencyRelation: null, emergencyPhone: null };

export type IdentityType = "national_id" | "passport" | "residence";
export type Gender = "male" | "female";
/** An employee's identity (M4, 20270121000004): read with hr.employees.manage at the employee's branch only (RLS); dates ISO. */
export type EmployeeIdentity = {
  idType: IdentityType | null; idNumber: string | null; idExpiry: string | null; nationality: string | null; dateOfBirth: string | null;
  gender: Gender | null; socialInsuranceNo: string | null;
};

export type SalaryRow = { id: string; effectiveFrom: string; basic: number; currency: "SDG" | "USD" };
export type PayComponent = {
  id: string; code: string; nameAr: string; kind: "allowance" | "deduction" | "employer_contribution"; calc: "fixed" | "percent_of_basic";
  rate: number; isActive: boolean;
};
export type EmployeeComponent = { id: string; componentId: string; rate: number | null; effectiveFrom: string; effectiveTo: string | null };

export type Department = { id: string; nameAr: string; isActive: boolean };
export type LeaveType = { id: string; code: string; nameAr: string; nameEn: string | null; annualDays: number | null; paid: boolean; isActive: boolean };
export type HrSettings = { absenceDivisor: number; overtimeRate: number; lateRule: { graceMinutes: number; unit: "minute" | "hour" } };

export type AttendanceStatus = "present" | "absent" | "leave";
/** One stored exception of a day (q6: a plain present day is never stored). */
export type AttendanceDay = {
  employeeId: string; day: string; status: AttendanceStatus; leaveTypeId: string | null; lateMinutes: number; overtimeHours: number; note: string | null;
};

export type AdvanceStatus = "active" | "settled" | "cancelled";
/** A row of report_advances (20270120000009 F); a converted overpayment has no voucher (source 'payroll_correction'). */
export type AdvanceRow = {
  id: string; number: string; employee_id: string; employee_code: string | null; employee_name: string | null; employee_status: EmployeeStatus | null;
  ended_on: string | null; branch_id: string; advance_date: string; amount: number; installments: number; source: "voucher" | "payroll_correction";
  voucher_number: string | null; source_run_number: string | null; status: AdvanceStatus; cancelled_at: string | null; deducted: number;
  remaining: number; next_month: string | null; postponed: number;
};
export type Installment = { id: string; seq: number; month: string; amount: number; status: "scheduled" | "deducted" | "postponed"; postponeReason: string | null };
export type AdvanceDetail = {
  id: string; number: string; employeeId: string; employeeName: string; employeeCode: string; branchId: string; advanceDate: string; amount: number;
  installments: number; installmentAmount: number; startMonth: string; status: AdvanceStatus; notes: string | null; voucherId: string | null;
  payrollLineId: string | null; schedule: Installment[];
};

export type RunStatus = "draft" | "approved" | "paid" | "cancelled";
export type RunKind = "regular" | "correction";
export type RunRow = {
  id: string; number: string; month: string; branchId: string | null; kind: RunKind; correctsRunId: string | null; status: RunStatus;
  exchangeRate: number | null; reason: string | null; cancelReason: string | null; approvedAt: string | null;
};
export type ComponentAmount = { component_id?: string; code: string; name_ar: string; kind: PayComponent["kind"]; amount: number };
export type PayrollLine = {
  id: string; employeeId: string; employeeCode: string; fullName: string; branchId: string; salaryCurrency: "SDG" | "USD"; salaryBasic: number;
  daysServed: number; absentDays: number; lateMinutes: number; overtimeHours: number; basic: number; allowances: number; deductions: number;
  employerContributions: number; absence: number; late: number; overtime: number; advances: number; adjustments: number; net: number; paidAmount: number;
  components: ComponentAmount[]; adjustmentRows: { id: string; kind: AdjustmentKind; amount: number; reason: string }[];
  /** the employee's phone (the payslip goes to it on WhatsApp) */
  phone: string | null;
};
export type AdjustmentKind = "bonus" | "penalty" | "end_of_service" | "other";
export type RunDetail = RunRow & {
  /** the company as the run was approved (T7-A1), null for a draft: what its paper and the payslips show */
  sellerSnapshot?: unknown;
  correctsRunNumber: string | null; lines: PayrollLine[]; corrections: { id: string; number: string; status: RunStatus }[] };

/** Report shapes (20270120000009): rows and totals as the RPCs return them. */
export type ReportResult = { rows: Record<string, unknown>[]; totals?: Record<string, unknown>; employees?: Record<string, unknown>[]; truncated?: boolean };
