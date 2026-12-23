"use server";

import type { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { attachmentAddSchema, attachmentRefSchema } from "./schemas";
import { attachmentsService } from "./service";

// Order per TRD 08 §2: zod first, then the session, then one service call.
async function run<S extends z.ZodType, T>(schema: S, input: unknown, call: (data: z.output<S>) => Promise<ActionResult<T>>): Promise<ActionResult<T>> {
  const parsed = schema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await attachmentsService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return call(parsed.data);
}

/** «أضف مرفقاً» (FormData: companyId, docType, docId, fileId, name, file), a picture already made small on the device. */
export async function addAttachmentAction(form: FormData) {
  return run(attachmentAddSchema, Object.fromEntries(form), attachmentsService.add);
}
export async function removeAttachmentAction(input: z.input<typeof attachmentRefSchema>) {
  return run(attachmentRefSchema, input, (d) => attachmentsService.remove(d.companyId, d.id));
}
/** A short-lived link to one attachment, for who sees its document. */
export async function openAttachmentAction(input: z.input<typeof attachmentRefSchema>) {
  return run(attachmentRefSchema, input, (d) => attachmentsService.sign(d.companyId, d.id));
}
