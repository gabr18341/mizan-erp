"use server";

import type { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import { SYNC_MAX_BYTES, syncBatchBytes, UPLOADER_CHANGED } from "@/pos/protocol";
import type { SyncResponse } from "@/pos/protocol";
import { posService } from "./service";
import { setPosPinSchema, syncPosBatchSchema } from "./schemas";
import type { PosPinResult } from "./schemas";

// The upload of the device's outbox (the sync worker's transport). Order per TRD 08 §2: zod, then the session, then one
// service call. pos_sync is idempotent by client_uuid, so the worker may send the same batch again.
// The action's schema adds the byte cap the device cuts its requests to (SYNC_MAX_BYTES, measured by syncBatchBytes: one constant
// and one measure for both sides). The Server Action body limit is ~4 MB for the receipt image, so without it a client could hand
// pos_sync a batch eight times what the device ever sends (review M1).
const syncInputSchema = syncPosBatchSchema.refine((i) => syncBatchBytes(i.batch.docs) <= SYNC_MAX_BYTES, { path: ["batch", "docs"], message: "too_large" });

export async function syncPosBatchAction(input: z.input<typeof syncPosBatchSchema>): Promise<ActionResult<SyncResponse>> {
  const parsed = syncInputSchema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  const me = await posService.currentUserId();
  if (!me) return fail("NOT_AUTHENTICATED");
  const { companyId, terminalId, batch, uploaderUserId } = parsed.data;
  // O41: the device uploads a member's documents only under that member's session. Another account signed in on this browser since the
  // device last heard `me` (an expired session, then someone else's sign-in) would upload them as its own and the server would refuse
  // every one (CASHIER_NOT_UPLOADER): nothing is sent, the device learns who is signed in and uploads only what is theirs
  if (uploaderUserId && uploaderUserId !== me) return fail("VALIDATION_FAILED", UPLOADER_CHANGED);
  return posService.sync(companyId, terminalId, batch as Json);
}

// The signed-in member sets (4-6 digits) or clears (null) their OWN offline POS PIN (pos_pin_set: pos.use, 5 an hour). Changing or
// clearing an existing PIN needs the current one. The PINs are never logged and never stored by the app: the server keeps the bcrypt
// hash, which the till then receives with its data.
export async function setPosPinAction(input: z.input<typeof setPosPinSchema>): Promise<ActionResult<PosPinResult>> {
  const parsed = setPosPinSchema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await posService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return posService.setPosPin(parsed.data.companyId, parsed.data.pin, parsed.data.currentPin ?? null);
}
