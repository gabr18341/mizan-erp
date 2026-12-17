"use server";

import { headers } from "next/headers";
import { after } from "next/server";
import type { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import { platformService } from "@/features/platform/service";
import { billingService } from "./service";
import type { SubmitResult } from "./service";
import {
  approveSchema, methodSchema, planSchema, receiptOpenSchema, receiptUploadSchema, rejectSchema, settingsSchema, submitRequestSchema,
} from "./schemas";

// Order per TRD 08 §2: zod first, then the session, then one service call. Not exported: a "use server" module exports async functions only.
async function run<S extends z.ZodType>(schema: S, input: unknown, call: (data: z.output<S>) => Promise<ActionResult<Json>>): Promise<ActionResult<Json>> {
  const parsed = schema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await platformService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return call(parsed.data);
}

/** The transfer receipt image (required on the request): stored under the company's folder; the bucket policy checks settings.manage. */
export async function uploadSubscriptionReceiptAction(form: FormData): Promise<ActionResult<{ path: string }>> {
  const parsed = receiptUploadSchema.safeParse({ companyId: form.get("companyId"), file: form.get("file") });
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await platformService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return billingService.uploadReceipt(parsed.data.companyId, parsed.data.file);
}

/**
 * subscription_request_submit; when a NEW request is stored, the platform team is e-mailed AFTER the answer is sent (next/server `after`):
 * the e-mail never delays nor fails the owner's request (owner decision 6b).
 */
export async function submitSubscriptionRequestAction(input: z.input<typeof submitRequestSchema>): Promise<ActionResult<Json>> {
  const res = await run(submitRequestSchema, input, billingService.submit);
  if (res.ok) {
    const h = await headers();
    const origin = h.get("origin") ?? (h.get("host") ? `https://${h.get("host")}` : null);
    const companyId = (input as { companyId: string }).companyId;
    const result = res.data as unknown as SubmitResult;
    after(() => billingService.notifyNewRequest(companyId, result, origin).then(() => undefined));
  }
  return res;
}

/** A short-lived link to a receipt image (company settings managers and platform admins: the storage policy decides). */
export async function openSubscriptionReceiptAction(path: string): Promise<ActionResult<{ url: string }>> {
  const parsed = receiptOpenSchema.safeParse({ path });
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await platformService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return billingService.signReceipt(parsed.data.path);
}

// ------------------------------------------------------------ platform admins (the RPCs check platform_admins)
export async function approveSubscriptionRequestAction(input: z.input<typeof approveSchema>) {
  return run(approveSchema, input, billingService.approve);
}
export async function rejectSubscriptionRequestAction(input: z.input<typeof rejectSchema>) {
  return run(rejectSchema, input, billingService.reject);
}
export async function upsertPlanAction(input: z.input<typeof planSchema>) {
  return run(planSchema, input, billingService.planUpsert);
}
export async function upsertPaymentMethodAction(input: z.input<typeof methodSchema>) {
  return run(methodSchema, input, billingService.methodUpsert);
}
export async function setPlatformSettingsAction(input: z.input<typeof settingsSchema>) {
  return run(settingsSchema, input, billingService.settingsSet);
}
