import { z } from "zod";
import { earlierSchema } from "@/lib/actions/earlier-schema";
import { normalizePhone } from "@/lib/whatsapp";
import { isReceiptPath, receiptProblem } from "./receipt-file";

// Light UX-level validation for the subscription Actions; the RPCs remain the authority (TRD 08 §2).
const text = (max: number) => z.string().trim().min(1).max(max);
const optional = (max: number) => z.string().trim().max(max).nullable().optional();
const money = z.number().min(0).lt(1_000_000_000);

export const companyRefSchema = z.object({ companyId: z.uuid() });

export const receiptUploadSchema = z.object({
  companyId: z.uuid(),
  file: z.instanceof(File).refine((f) => receiptProblem(f) !== "type", { message: "type" })
    .refine((f) => receiptProblem(f) !== "size", { message: "size" }),
});

export const submitRequestSchema = z.object({
  companyId: z.uuid(),
  requestId: z.uuid(),
  planCode: text(30),
  period: z.enum(["month", "year"]),
  extraBranches: z.number().int().min(0).max(100),
  extraUsers: z.number().int().min(0).max(500),
  // T005 Task 10c: no transfer when nothing is due (a downgrade, or the credit covers it): the payment keys are left out together;
  // the RPC decides what is due and refuses missing ones (required) or extra ones (not_needed)
  paymentMethodId: z.uuid().optional(),
  transactionNo: text(100).optional(),
  transferDate: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional(),
  amount: z.number().positive().lt(1_000_000_000_000).optional(),
  receiptPath: z.string().max(500).refine(isReceiptPath, { message: "invalid" }).optional(),
});
export type SubmitRequestInput = z.infer<typeof submitRequestSchema>;

export const receiptOpenSchema = z.object({ path: z.string().max(200).refine(isReceiptPath, { message: "invalid" }) });

export const approveSchema = z.object({ requestId: z.uuid(), note: optional(500) });
export type ApproveInput = z.infer<typeof approveSchema>;
export const rejectSchema = z.object({ requestId: z.uuid(), reason: text(500) });
export type RejectInput = z.infer<typeof rejectSchema>;

export const planSchema = z.object({
  earlier: earlierSchema,
  code: z.string().regex(/^[a-z][a-z0-9_]{1,29}$/),
  name: text(120),
  nameEn: optional(120),
  maxBranches: z.number().int().min(1).max(1000),
  maxUsers: z.number().int().min(1).max(100000).nullable(),
  maxTerminals: z.number().int().min(1).max(100000).nullable(),
  priceMonthly: money,
  priceYearly: money.nullable(),
  extraBranchMonthly: money.nullable(),
  extraUserMonthly: money.nullable(),
  currency: z.enum(["USD", "SDG"]),
  isActive: z.boolean(),
  sort: z.number().int().min(0).max(1000),
});
export type PlanInput = z.infer<typeof planSchema>;

export const methodSchema = z.object({
  earlier: earlierSchema,
  id: z.uuid().optional(),
  nameAr: text(120),
  nameEn: optional(120),
  bankName: optional(120),
  accountHolder: optional(120),
  accountNumber: optional(60),
  instructionsAr: optional(1000),
  instructionsEn: optional(1000),
  isActive: z.boolean(),
  sort: z.number().int().min(0).max(1000),
});
export type MethodInput = z.infer<typeof methodSchema>;

/** fix round 1 (m2): the platform WhatsApp number must be one wa.me can open (src/lib/whatsapp normalizePhone); empty = none. */
export const settingsSchema = z.object({
  whatsappNumber: z.string().trim().max(30).nullable().refine((v) => !v || normalizePhone(v) !== null, { message: "invalid" }),
});
export type SettingsInput = z.infer<typeof settingsSchema>;
