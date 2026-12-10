import { z } from "zod";
import { REASON_MAX } from "@/lib/pos/sync-issues";

// The board's one action (sync_issue_resolve). The browser sends the issue's id and the person's CHANGES only; the corrected document is
// built on the server from the issue's stored device payload (never from a document the browser sends). The RPC is the authority.

const lineEdit = z.object({
  index: z.number().int().min(0).max(999),
  itemId: z.uuid(),
  itemUnitId: z.uuid(),
  batchId: z.uuid().nullable(),
});

export const resolveIssueSchema = z.object({
  companyId: z.uuid(),
  issueId: z.uuid(),
  action: z.enum(["retry", "discard", "accept"]),
  reason: z.string().trim().max(REASON_MAX).optional(),
  edits: z.object({
    customerId: z.uuid().nullable().optional(),
    number: z.string().trim().min(1).max(64).optional(),
    lines: z.array(lineEdit).max(1000).optional(),
  }).optional(),
});
