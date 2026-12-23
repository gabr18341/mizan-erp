import { z } from "zod";
import { cashConfirmSchema } from "@/lib/actions/cash-confirm-schema";
import { earlierSchema } from "@/lib/actions/earlier-schema";
import { parseAmountInput } from "@/lib/money";

// Light UX-level validation of the HR forms (T005 Task 12); the RPCs are the authority (TRD 08 §2). Amounts are typed text (Arabic digits
// and separators accepted) and travel as ASCII decimal strings; the service turns them into JSON numbers.

function decimalText(scale: number, opts: { zero?: boolean; signed?: boolean } = {}) {
  return z.string().trim().min(1).transform((s, ctx) => {
    const v = parseAmountInput(s);
    const decimals = v?.split(".")[1]?.length ?? 0;
    const num = v === null ? NaN : Number(v);
    const signOk = opts.signed ? true : !v?.startsWith("-");
    const sizeOk = opts.signed ? num !== 0 || !!opts.zero : opts.zero ? num >= 0 : num > 0;
    if (v === null || !signOk || decimals > scale || !sizeOk || Math.abs(num) >= 1_000_000_000_000) {
      ctx.addIssue({ code: "custom", message: "invalid" });
      return z.NEVER;
    }
    return v;
  });
}
const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const month = z.string().regex(/^\d{4}-(0[1-9]|1[0-2])$/);
const nullableText = (max: number) => z.string().trim().max(max).nullable().optional().transform((s) => (s === undefined ? undefined : s ? s : null));
const reason = z.string().trim().min(1).max(400);
const company = { companyId: z.uuid() };

export const employeeSchema = z.object({
  requestId: z.uuid().optional(),
  ...company,
  id: z.uuid().optional(),
  code: z.string().trim().max(30).regex(/^\S*$/).nullable().optional().transform((s) => (s === undefined ? undefined : s ? s : null)),
  fullName: z.string().trim().min(1).max(200).optional(),
  phone: nullableText(30),
  branchId: z.uuid().optional(),
  departmentId: z.uuid().nullable().optional(),
  departmentName: z.string().trim().min(1).max(120).optional(),
  jobTitle: nullableText(120),
  memberId: z.uuid().nullable().optional(),
  payMethod: z.enum(["cash", "bank"]).optional(),
  bankAccount: nullableText(60),
  hiredOn: date.optional(),
  endedOn: date.nullable().optional(),
  notes: nullableText(1000),
  // T009: his contact data, sent together by the form of a member who manages employees
  contact: z.object({ email: nullableText(254), address: nullableText(500), emergencyName: nullableText(200), emergencyRelation: nullableText(60), emergencyPhone: nullableText(30) }).optional(),
});
export type EmployeeInput = z.output<typeof employeeSchema>;

/** employee_identity_set (M4): only the keys the form changed; null clears one. The RPC normalises and judges every value. */
export const identitySchema = z.object({
  ...company, employeeId: z.uuid(),
  idType: z.enum(["national_id", "passport", "residence"]).nullable().optional(),
  idNumber: z.string().trim().min(1).max(60).nullable().optional(),
  idExpiry: date.nullable().optional(),
  nationality: z.string().trim().min(1).max(60).nullable().optional(),
  dateOfBirth: date.nullable().optional(),
  gender: z.enum(["male", "female"]).nullable().optional(),
  socialInsuranceNo: z.string().trim().min(1).max(30).nullable().optional(),
});
export type IdentityInput = z.output<typeof identitySchema>;

export const salarySchema = z.object({
  requestId: z.uuid().optional(),
  ...company, employeeId: z.uuid(), effectiveFrom: date, basic: decimalText(2, { zero: true }), currency: z.enum(["SDG", "USD"]) });
export const componentSchema = z.object({
  requestId: z.uuid().optional(),
  ...company, employeeId: z.uuid(), componentId: z.uuid(), rate: decimalText(4, { zero: true }).optional(), effectiveFrom: date, effectiveTo: date.optional(),
});
export const payComponentSchema = z.object({ ...company, id: z.uuid(), rate: decimalText(4, { zero: true }).optional(), isActive: z.boolean().optional() });

export const employeesImportValidateSchema = z.object({ ...company, rows: z.array(z.record(z.string(), z.string().max(500))).min(1).max(1001) });
export const employeesImportApplySchema = employeesImportValidateSchema.extend({ requestId: z.uuid(), fileName: z.string().max(200).optional() });

const attendanceRow = z.object({
  employee_id: z.uuid(), day: date, status: z.enum(["present", "absent", "leave"]), leave_type_id: z.uuid().optional(),
  late_minutes: z.number().int().min(0).max(1440).optional(), overtime_hours: z.number().min(0).max(24).optional(), note: z.string().max(200).optional(),
});
export const attendanceSchema = z.object({ ...company, rows: z.array(attendanceRow).min(1).max(3000) });
export const attendanceImportSchema = z.object({ ...company, rows: z.array(z.record(z.string(), z.string().max(200))).min(1).max(3001), fileName: z.string().max(200).optional() });

export const advanceSchema = z.object({
  ...company, requestId: z.uuid(), employeeId: z.uuid(), amount: decimalText(2), installments: z.number().int().min(1).max(60).optional(),
  installmentAmount: decimalText(2).optional(), startMonth: month, cashAccountId: z.uuid(), notes: z.string().trim().max(500).optional(),
  cashConfirm: cashConfirmSchema,
});
export type AdvanceInput = z.output<typeof advanceSchema>;
export const postponeSchema = z.object({ ...company, installmentId: z.uuid(), reason });
export const advanceCancelSchema = z.object({ ...company, advanceId: z.uuid(), voucherId: z.uuid().nullable(), reason });

export const runCreateSchema = z.object({ earlier: earlierSchema, ...company, month, branchId: z.uuid().nullable() });
export const runIdSchema = z.object({ ...company, runId: z.uuid() });
export const runReasonSchema = runIdSchema.extend({ reason });
export const lineAdjustSchema = z.object({
  requestId: z.uuid().optional(),
  ...company, lineId: z.uuid(), id: z.uuid().optional(), remove: z.boolean().optional(),
  kind: z.enum(["bonus", "penalty", "end_of_service", "other"]).optional(), amount: decimalText(2, { signed: true }).optional(), reason: reason.optional(),
});
export const runPaySchema = runIdSchema.extend({ cashAccountId: z.uuid(), employeeIds: z.array(z.uuid()).min(1).max(5000).nullable(), cashConfirm: cashConfirmSchema });
export const payslipSchema = z.object({ ...company, lineId: z.uuid() });

export const settingsSchema = z.object({
  // the server's bounds (20270120000012 C): divisor 1..31, overtime 0..10 with 3 decimals, grace 0..240 minutes
  ...company, absenceDivisor: z.number().int().min(1).max(31).optional(),
  overtimeRate: decimalText(3, { zero: true }).refine((v) => Number(v) <= 10, { message: "invalid" }).optional(),
  graceMinutes: z.number().int().min(0).max(240).optional(), unit: z.enum(["minute", "hour"]).optional(),
});
export const leaveTypeSchema = z.object({
  requestId: z.uuid().optional(),
  ...company, id: z.uuid().optional(), nameAr: z.string().trim().min(1).max(120).optional(), paid: z.boolean().optional(),
  annualDays: z.number().int().min(0).max(366).nullable().optional(), isActive: z.boolean().optional(),
});
export const departmentSchema = z.object({
  requestId: z.uuid().optional(),
  ...company, id: z.uuid().optional(), nameAr: z.string().trim().min(1).max(120).optional(), isActive: z.boolean().optional() });
