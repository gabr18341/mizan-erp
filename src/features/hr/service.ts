import "server-only";
import { nameKept, nameRecorded, unlessMade } from "@/lib/actions/recorded";
import type { Earlier } from "@/lib/actions/recorded";
import type { ErrorCode } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import type { AdvanceRow, ReportResult } from "@/types/hr";
import { hrRepo } from "./repository";
import { identitySetResult } from "./identity-model";
import type { AdvanceInput, EmployeeInput, IdentityInput } from "./schemas";

const compact = (o: Record<string, Json | undefined>): Record<string, Json> =>
  Object.fromEntries(Object.entries(o).filter(([, v]) => v !== undefined)) as Record<string, Json>;

/** The p_employee of employee_upsert (20270120000007 B): only the keys the input carries (absent = unchanged, null = cleared). */
export function employeePayload(i: Omit<EmployeeInput, "companyId">): Json {
  return compact({
    id: i.id, request_id: i.requestId, code: i.code, full_name: i.fullName, phone: i.phone, branch_id: i.branchId, department_id: i.departmentName ? undefined : i.departmentId,
    department_name: i.departmentName, job_title: i.jobTitle, member_id: i.memberId, pay_method: i.payMethod, bank_account_display: i.bankAccount,
    hired_on: i.hiredOn, ended_on: i.endedOn, notes: i.notes,
    ...(i.contact ? { email: i.contact.email, address: i.contact.address,
      emergency_contact: { name: i.contact.emergencyName ?? null, relation: i.contact.emergencyRelation ?? null, phone: i.contact.emergencyPhone ?? null } } : {}),
  });
}

/** The p_identity of employee_identity_set (20270121000004 D): only the keys the input carries (absent = unchanged, null = cleared). */
export function identityPayload(employeeId: string, i: Omit<IdentityInput, "companyId" | "employeeId">): Json {
  return compact({
    employee_id: employeeId, id_type: i.idType, id_number: i.idNumber, id_expiry: i.idExpiry, nationality: i.nationality, date_of_birth: i.dateOfBirth,
    gender: i.gender, social_insurance_no: i.socialInsuranceNo,
  });
}

/** The p_advance of advance_create (20270120000007 H). start_month 'YYYY-MM' as the RPC reads it. */
export function advancePayload(i: Omit<AdvanceInput, "companyId">): Json {
  return compact({
    request_id: i.requestId, employee_id: i.employeeId, amount: Number(i.amount), installments: i.installmentAmount ? undefined : i.installments,
    installment_amount: i.installmentAmount ? Number(i.installmentAmount) : undefined, start_month: i.startMonth, cash_account_id: i.cashAccountId,
    notes: i.notes || undefined,
  });
}

/** A device file's row for attendance_import: numbers as JSON numbers when they are numbers (the server refuses anything else by row). */
export function attendanceImportRow(r: Record<string, string>): Json {
  const out: Record<string, Json> = {};
  for (const [k, v] of Object.entries(r)) {
    if ((k === "late_minutes" || k === "overtime_hours") && /^\d+(\.\d+)?$/.test(v)) out[k] = Number(v);
    else out[k] = v;
  }
  return out;
}

const repo = hrRepo;
export const hrService = {
  currentUserId: repo.currentUserId,
  employees: repo.employees,
  contact: repo.contact,
  employee: repo.employee,
  departments: repo.departments,
  leaveTypes: repo.leaveTypes,
  settings: repo.settings,
  payComponents: repo.payComponents,
  salaries: repo.salaries,
  identity: repo.identity,
  employeeComponents: repo.employeeComponents,
  attendanceDay: repo.attendanceDay,
  advance: repo.advance,
  runs: repo.runs,
  run: repo.run,
  hasPayroll: repo.hasPayroll,
  companyZone: repo.companyZone,

  saveEmployee: async (companyId: string, i: Omit<EmployeeInput, "companyId">) =>
    nameKept(await repo.employeeUpsert(companyId, employeePayload(i)), (id) => repo.recordedAs("employees", companyId, id), i.fullName),
  // the unraised collision answer (20270121000004 H) becomes the DUPLICATE {field} the screen already shows
  setIdentity: async (companyId: string, employeeId: string, i: Omit<IdentityInput, "companyId" | "employeeId">) =>
    identitySetResult(await repo.identitySet(companyId, identityPayload(employeeId, i))),
  setSalary: async (companyId: string, employeeId: string, i: { effectiveFrom: string; basic: string; currency: "SDG" | "USD"; requestId?: string }) =>
    nameKept(await repo.salarySet(companyId, employeeId, compact({ effective_from: i.effectiveFrom, basic: Number(i.basic), currency: i.currency, request_id: i.requestId })),
      (id) => repo.recordedAs("employee_salary", companyId, id), i.effectiveFrom, { replaces: true }),
  setComponent: async (companyId: string, employeeId: string, i: { componentId: string; rate?: string; effectiveFrom: string; effectiveTo?: string; requestId?: string }) =>
    nameKept(await repo.componentSet(companyId, employeeId,
      compact({ component_id: i.componentId, rate: i.rate === undefined ? undefined : Number(i.rate), effective_from: i.effectiveFrom, effective_to: i.effectiveTo, request_id: i.requestId })),
      (id) => repo.recordedAs("employee_components", companyId, id), i.effectiveFrom, { replaces: true, itself: (was) => was.label === i.effectiveFrom && was.of === i.componentId }),
  savePayComponent: (companyId: string, i: { id: string; rate?: string; isActive?: boolean }) =>
    repo.payComponentUpsert(companyId, compact({ id: i.id, rate: i.rate === undefined ? undefined : Number(i.rate), is_active: i.isActive })),
  importValidate: (companyId: string, rows: Record<string, string>[]) => repo.importValidate(companyId, rows),
  importApply: async (companyId: string, rows: Record<string, string>[], requestId: string, fileName?: string) =>
    nameRecorded(await repo.importApply(companyId, compact({ rows, request_id: requestId, file_name: fileName })), () => repo.recordedUnder("import_jobs", companyId, requestId)),

  recordAttendance: (companyId: string, rows: Json) => repo.attendanceRecord(companyId, rows),
  importAttendance: (companyId: string, rows: Record<string, string>[], fileName?: string) =>
    repo.attendanceImport(companyId, compact({ rows: rows.map(attendanceImportRow), file_name: fileName })),

  createAdvance: async (companyId: string, i: Omit<AdvanceInput, "companyId">) =>
    nameRecorded(await repo.advanceCreate(companyId, advancePayload(i), i.cashConfirm), () => repo.recordedUnder("employee_advances", companyId, i.requestId)),
  postpone: repo.installmentPostpone,
  /** «ألغِ السلفة»: an advance paid from a box is cancelled by its voucher (voucher_cancel); a converted one by advance_cancel (Task 8 Q). */
  cancelAdvance: (companyId: string, advanceId: string, voucherId: string | null, reason: string) =>
    voucherId ? repo.voucherCancel(companyId, voucherId, reason) : repo.advanceCancel(companyId, advanceId, reason),

  /** One run of a month and branch (the RPC refuses a second): another month or branch after a lost answer is a second draft run, so the first is named. */
  createRun: (companyId: string, month: string, branchId: string | null, earlier?: Earlier) =>
    unlessMade(earlier && { ...earlier, names: earlier.names.map((m) => `${m}-01`) }, (e) => repo.madeSince("payroll_runs", companyId, e, { kind: "regular" }), () => repo.runCreate(companyId, `${month}-01`, branchId),
      // the RPC refuses a second run of the month that covers the same branch
      (was) => was.about === `${month}-01` && (!was.of || !branchId || was.of === branchId)),
  recalculate: repo.runRecalculate,
  adjustLine: async (companyId: string, lineId: string, i: { id?: string; remove?: boolean; kind?: string; amount?: string; reason?: string; requestId?: string }) =>
    nameKept(await repo.lineAdjust(companyId, lineId,
      compact({ id: i.id, remove: i.remove, kind: i.kind, amount: i.amount === undefined ? undefined : Number(i.amount), reason: i.reason, request_id: i.requestId })),
      (id) => repo.recordedAs("payroll_adjustments", companyId, id), i.reason),
  approve: repo.runApprove,
  pay: repo.runPay,
  cancelRun: repo.runCancel,
  correctRun: repo.runCorrect,
  payslipToken: repo.payslipToken,

  /**
   * The advances page's rows (report_advances). With a branch: those paid in it. The RPC names an employee only when his CURRENT branch is
   * among the asked ones, so one who has moved since would lose his name with a branch chosen: his name is read as the member may read it.
   */
  async advances(companyId: string, opts: { status: AdvanceRow["status"]; branchId?: string | null }): Promise<{ data: { rows: AdvanceRow[] } | null }> {
    const res = await hrService.report(companyId, "advances", { status: opts.status, ...(opts.branchId ? { branch_ids: [opts.branchId] } : {}) });
    if (!res.data) return { data: null };
    const rows = res.data.rows as unknown as AdvanceRow[];
    const unnamed = opts.branchId ? [...new Set(rows.filter((r) => r.employee_name === null).map((r) => r.employee_id))] : [];
    if (unnamed.length === 0) return { data: { rows } };
    const names = await repo.employeeNames(companyId, unnamed);
    return { data: { rows: rows.map((r) => ({ ...r, employee_name: r.employee_name ?? names.get(r.employee_id) ?? null })) } };
  },
  /** A report's result, or null when the member may not read it (INSUFFICIENT_PERMISSION) or it failed; `code` says which. */
  async report(companyId: string, name: "payroll_summary" | "advances" | "attendance" | "leave_balances", filters: Record<string, Json | undefined>):
    Promise<{ data: ReportResult | null; code: ErrorCode | null; detail?: unknown }> {
    const res = await repo.report(companyId, name, compact(filters));
    return res.ok ? { data: res.data as unknown as ReportResult, code: null } : { data: null, code: res.code, detail: res.detail };
  },

  setSettings: (companyId: string, i: { absenceDivisor?: number; overtimeRate?: string; graceMinutes?: number; unit?: "minute" | "hour" }) =>
    repo.settingsSet(companyId, compact({
      absence_divisor: i.absenceDivisor, overtime_rate: i.overtimeRate === undefined ? undefined : Number(i.overtimeRate),
      late_rule: i.graceMinutes === undefined && i.unit === undefined ? undefined : compact({ grace_minutes: i.graceMinutes, unit: i.unit }),
    })),
  saveLeaveType: async (companyId: string, i: { id?: string; nameAr?: string; paid?: boolean; annualDays?: number | null; isActive?: boolean; requestId?: string }) =>
    nameKept(await repo.leaveTypeUpsert(companyId, compact({ id: i.id, name_ar: i.nameAr, paid: i.paid, annual_days: i.annualDays, is_active: i.isActive, request_id: i.requestId })),
      (id) => repo.recordedAs("leave_types", companyId, id), i.nameAr),
  saveDepartment: async (companyId: string, i: { id?: string; nameAr?: string; isActive?: boolean; requestId?: string }) =>
    nameKept(await repo.departmentUpsert(companyId, compact({ id: i.id, name_ar: i.nameAr, is_active: i.isActive, request_id: i.requestId })),
      (id) => repo.recordedAs("departments", companyId, id), i.nameAr, { unique: true }),
};
