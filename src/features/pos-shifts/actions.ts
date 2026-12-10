"use server";

import { refresh } from "next/cache";
import type { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import { posShiftsService } from "./service";
import { closeShiftSchema } from "./schemas";

/**
 * «أقفل الوردية» online (O41): a branch supervisor closes a shift its cashier left open on a device (pos_shift_close; the server allows the
 * shift's cashier or a holder of pos.sync.resolve at its branch, records the closer, keeps the over / short on the shift). Order per TRD 08
 * §2: zod, the session, one service call; the page is read again on success. The device learns it at its next contact.
 */
export async function closeShiftOnlineAction(input: z.input<typeof closeShiftSchema>) {
  const parsed = closeShiftSchema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await posShiftsService.currentUserId())) return fail("NOT_AUTHENTICATED");
  const res = await posShiftsService.close(parsed.data.companyId, parsed.data.shiftId, parsed.data.counted);
  if (res.ok) refresh();
  return res;
}
