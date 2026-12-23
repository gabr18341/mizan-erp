"use server";

import { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import { hrService } from "./service";
import {
  advanceCancelSchema, advanceSchema, attendanceImportSchema, attendanceSchema, componentSchema, departmentSchema, employeeSchema, employeesImportApplySchema,
  employeesImportValidateSchema, identitySchema, leaveTypeSchema, lineAdjustSchema, payComponentSchema, payslipSchema, postponeSchema, runCreateSchema,
  runIdSchema, runPaySchema, runReasonSchema, salarySchema, settingsSchema,
} from "./schemas";

// Order per TRD 08 §2: zod first, then the session, then exactly one service call. Not exported (a "use server" module exports async
// functions only).
async function run<S extends z.ZodType, T>(schema: S, input: unknown, call: (data: z.output<S>) => Promise<ActionResult<T>>): Promise<ActionResult<T>> {
  const parsed = schema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await hrService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return call(parsed.data);
}

/** «احفظ الموظف» (employee_upsert; hr.employees.manage is the RPC's). */
export async function saveEmployeeAction(input: z.input<typeof employeeSchema>) {
  return run(employeeSchema, input, ({ companyId, ...rest }) => hrService.saveEmployee(companyId, rest));
}
/** «احفظ بيانات الهوية» (employee_identity_set; hr.employees.manage at the employee's branch is the RPC's). */
export async function saveIdentityAction(input: z.input<typeof identitySchema>) {
  return run(identitySchema, input, ({ companyId, employeeId, ...rest }) => hrService.setIdentity(companyId, employeeId, rest));
}
/** «احفظ الراتب» (employee_salary_set; hr.employees.manage and hr.payroll.view). */
export async function setSalaryAction(input: z.input<typeof salarySchema>) {
  return run(salarySchema, input, ({ companyId, employeeId, ...rest }) => hrService.setSalary(companyId, employeeId, rest));
}
/** «أضف البند» to an employee (employee_component_set). */
export async function setComponentAction(input: z.input<typeof componentSchema>) {
  return run(componentSchema, input, ({ companyId, employeeId, ...rest }) => hrService.setComponent(companyId, employeeId, rest));
}
/** A pay component's rate or state from the HR settings (pay_component_upsert). */
export async function savePayComponentAction(input: z.input<typeof payComponentSchema>) {
  return run(payComponentSchema, input, ({ companyId, ...rest }) => hrService.savePayComponent(companyId, rest));
}
/** The employees import: validate the file's rows, then apply them once (one request id). */
export async function validateEmployeesImportAction(input: z.input<typeof employeesImportValidateSchema>) {
  return run(employeesImportValidateSchema, input, (d) => hrService.importValidate(d.companyId, d.rows));
}
export async function applyEmployeesImportAction(input: z.input<typeof employeesImportApplySchema>) {
  return run(employeesImportApplySchema, input, (d) => hrService.importApply(d.companyId, d.rows, d.requestId, d.fileName));
}

/** «احفظ حضور اليوم» (attendance_record: only the changed rows; atomic). */
export async function recordAttendanceAction(input: z.input<typeof attendanceSchema>) {
  return run(attendanceSchema, input, (d) => hrService.recordAttendance(d.companyId, d.rows as unknown as Json));
}
/** A fingerprint / spreadsheet file of attendance (attendance_import: codes resolved, atomic, 3000 rows at most). */
export async function importAttendanceAction(input: z.input<typeof attendanceImportSchema>) {
  return run(attendanceImportSchema, input, (d) => hrService.importAttendance(d.companyId, d.rows, d.fileName));
}

/** «اصرف السلفة» (advance_create; idempotent by request id). */
export async function createAdvanceAction(input: z.input<typeof advanceSchema>) {
  return run(advanceSchema, input, ({ companyId, ...rest }) => hrService.createAdvance(companyId, rest));
}
/** «أجّل القسط» (advance_installment_postpone). */
export async function postponeInstallmentAction(input: z.input<typeof postponeSchema>) {
  return run(postponeSchema, input, (d) => hrService.postpone(d.companyId, d.installmentId, d.reason));
}
/** «ألغِ السلفة»: its voucher (voucher_cancel) or, for a converted overpayment, advance_cancel. */
export async function cancelAdvanceAction(input: z.input<typeof advanceCancelSchema>) {
  return run(advanceCancelSchema, input, (d) => hrService.cancelAdvance(d.companyId, d.advanceId, d.voucherId, d.reason));
}

/** «أنشئ المسير» (payroll_run_create). */
export async function createRunAction(input: z.input<typeof runCreateSchema>) {
  return run(runCreateSchema, input, (d) => hrService.createRun(d.companyId, d.month, d.branchId, d.earlier));
}
export async function recalculateRunAction(input: z.input<typeof runIdSchema>) {
  return run(runIdSchema, input, (d) => hrService.recalculate(d.companyId, d.runId));
}
/** «عدّل» a line: a bonus, a penalty, end of service or other, with its reason (payroll_line_adjust). */
export async function adjustLineAction(input: z.input<typeof lineAdjustSchema>) {
  return run(lineAdjustSchema, input, ({ companyId, lineId, ...rest }) => hrService.adjustLine(companyId, lineId, rest));
}
export async function approveRunAction(input: z.input<typeof runIdSchema>) {
  return run(runIdSchema, input, (d) => hrService.approve(d.companyId, d.runId));
}
/** «اصرف الرواتب»: all that is owed, or the employees picked (payroll_run_pay). */
export async function payRunAction(input: z.input<typeof runPaySchema>) {
  return run(runPaySchema, input, (d) => hrService.pay(d.companyId, d.runId, d.cashAccountId, d.employeeIds, d.cashConfirm));
}
export async function cancelRunAction(input: z.input<typeof runReasonSchema>) {
  return run(runReasonSchema, input, (d) => hrService.cancelRun(d.companyId, d.runId, d.reason));
}
/** «صحّح المسير» (payroll_run_correct: a correction run of deltas). */
export async function correctRunAction(input: z.input<typeof runReasonSchema>) {
  return run(runReasonSchema, input, (d) => hrService.correctRun(d.companyId, d.runId, d.reason));
}
/** The payslip's public link (7 days) for WhatsApp or print. */
export async function payslipTokenAction(input: z.input<typeof payslipSchema>) {
  return run(payslipSchema, input, (d) => hrService.payslipToken(d.companyId, d.lineId));
}

/** «احفظ الإعدادات» (hr_settings_set). */
export async function saveHrSettingsAction(input: z.input<typeof settingsSchema>) {
  return run(settingsSchema, input, ({ companyId, ...rest }) => hrService.setSettings(companyId, rest));
}
export async function saveLeaveTypeAction(input: z.input<typeof leaveTypeSchema>) {
  return run(leaveTypeSchema, input, ({ companyId, ...rest }) => hrService.saveLeaveType(companyId, rest));
}
export async function saveDepartmentAction(input: z.input<typeof departmentSchema>) {
  return run(departmentSchema, input, ({ companyId, ...rest }) => hrService.saveDepartment(companyId, rest));
}
