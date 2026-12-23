"use server";

import type { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import { partyCategorySchema } from "./schemas";
import { partiesService } from "./service";

/** «احفظ التصنيف»: zod first, then the session, then one service call (TRD 08 §2). */
export async function savePartyCategoryAction(input: z.input<typeof partyCategorySchema>) {
  const parsed = partyCategorySchema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await partiesService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return partiesService.saveCategory(parsed.data);
}
