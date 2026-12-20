"use server";

import { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { AlertCounts } from "./alerts-model";
import { alertsService } from "./service";

const schema = z.object({ companyId: z.uuid(), branchId: z.uuid().optional() });

/**
 * The bell's counts (alerts_counts), read after the page is idle. The branch is the shell's current one (none = the member's branches);
 * it only narrows: the RPC never counts outside the member's scope. Order per TRD 08 §2: zod, the session, one call.
 */
export async function alertsCountsAction(companyId: string, branchId?: string): Promise<ActionResult<AlertCounts>> {
  const parsed = schema.safeParse({ companyId, branchId });
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await alertsService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return alertsService.counts(parsed.data.companyId, parsed.data.branchId ?? null);
}
