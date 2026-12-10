"use server";

import { refresh } from "next/cache";
import type { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import { posReviewService } from "./service";
import { resolveIssueSchema } from "./schemas";

/**
 * «أعد المحاولة» / «استبعد» / «أغلق المراجعة» of a POS sync issue (sync_issue_resolve). Order per TRD 08 §2: zod, the session, one
 * service call. On success the current page (the issue, its tab counts) is re-rendered in the same answer (refresh), and so is the board
 * the next time it is opened (it is read per request).
 */
export async function resolveIssueAction(input: z.input<typeof resolveIssueSchema>) {
  const parsed = resolveIssueSchema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await posReviewService.currentUserId())) return fail("NOT_AUTHENTICATED");
  const res = await posReviewService.resolve(parsed.data);
  if (res.ok) refresh();
  return res;
}
