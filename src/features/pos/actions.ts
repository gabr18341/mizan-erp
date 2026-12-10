"use server";

import type { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import type { SyncResponse } from "@/pos/protocol";
import { posService } from "./service";
import { setPosPinSchema, syncPosBatchSchema } from "./schemas";

// The upload of the device's outbox (the sync worker's transport). Order per TRD 08 §2: zod, then the session, then one
// service call. pos_sync is idempotent by client_uuid, so the worker may send the same batch again.
export async function syncPosBatchAction(input: z.input<typeof syncPosBatchSchema>): Promise<ActionResult<SyncResponse>> {
  const parsed = syncPosBatchSchema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await posService.currentUserId())) return fail("NOT_AUTHENTICATED");
  const { companyId, terminalId, batch } = parsed.data;
  return posService.sync(companyId, terminalId, batch as Json);
}

// The signed-in member sets (4-6 digits) or clears (null) their OWN offline POS PIN (pos_pin_set: pos.use, 5 an hour). The PIN is
// never logged and never stored by the app: the server keeps its bcrypt hash, which the till then receives with its data.
export async function setPosPinAction(input: z.input<typeof setPosPinSchema>): Promise<ActionResult<{ ok: true; has_pos_pin: boolean }>> {
  const parsed = setPosPinSchema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await posService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return posService.setPosPin(parsed.data.companyId, parsed.data.pin);
}
